#include "core/logger.h"

#include <chrono>
#include <ctime>
#include <cstring>
#include <cstdio>

#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif

namespace outlast {

char Logger::s_logPath[1024] = {0};
FILE* Logger::s_file = nullptr;
bool Logger::s_initialized = false;
std::mutex Logger::s_mutex;

static void Timestamp(char* out, size_t outSize) {
    using namespace std::chrono;
    auto now = system_clock::now();
    std::time_t t = system_clock::to_time_t(now);
    std::tm tm{};
#if defined(_WIN32)
    localtime_s(&tm, &t);
#else
    localtime_r(&t, &tm);
#endif
    auto ms = duration_cast<milliseconds>(now.time_since_epoch()) % 1000;
    std::snprintf(out, outSize, "%04d-%02d-%02d %02d:%02d:%02d.%03lld",
                  tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday,
                  tm.tm_hour, tm.tm_min, tm.tm_sec,
                  static_cast<long long>(ms.count()));
}

const char* Logger::LevelName(LogLevel level) {
    switch (level) {
        case LogLevel::Info: return "INFO";
        case LogLevel::Warn: return "WARN";
        case LogLevel::Error: return "ERROR";
    }
    return "INFO";
}

void Logger::Init(const char* logFilePath) {
    std::lock_guard<std::mutex> lock(s_mutex);
    if (s_initialized) {
        return;
    }
    if (logFilePath && logFilePath[0] != '\0') {
        std::snprintf(s_logPath, sizeof(s_logPath), "%s", logFilePath);
    } else {
        std::snprintf(s_logPath, sizeof(s_logPath), "outlast_port.log");
    }
    s_initialized = true;
    EnsureOpenLocked();
    if (s_file) {
        char ts[64];
        Timestamp(ts, sizeof(ts));
        std::fprintf(s_file, "==== Outlast Port log started %s ====\n", ts);
        std::fflush(s_file);
    }
}

void Logger::Shutdown() {
    std::lock_guard<std::mutex> lock(s_mutex);
    if (s_file) {
        char ts[64];
        Timestamp(ts, sizeof(ts));
        std::fprintf(s_file, "==== Outlast Port log closed %s ====\n", ts);
        std::fflush(s_file);
        std::fclose(s_file);
        s_file = nullptr;
    }
    s_initialized = false;
}

const char* Logger::GetLogPath() {
    return s_logPath;
}

void Logger::EnsureOpenLocked() {
    if (!s_initialized) {
        s_initialized = true;
        if (s_logPath[0] == '\0') {
            std::snprintf(s_logPath, sizeof(s_logPath), "outlast_port.log");
        }
    }
    if (!s_file && s_logPath[0] != '\0') {
        s_file = std::fopen(s_logPath, "a");
    }
}

void Logger::WriteLineLocked(const char* line) {
    EnsureOpenLocked();
    if (s_file) {
        std::fputs(line, s_file);
        std::fputc('\n', s_file);
        std::fflush(s_file);
    }
    // Also mirror to stderr for CI/device console visibility.
    std::fputs(line, stderr);
    std::fputc('\n', stderr);
}

void Logger::Log(LogLevel level, const char* tag, const char* fmt, ...) {
    char msg[2048];
    va_list args;
    va_start(args, fmt);
    std::vsnprintf(msg, sizeof(msg), fmt ? fmt : "", args);
    va_end(args);

    char ts[64];
    Timestamp(ts, sizeof(ts));

    char line[2300];
    std::snprintf(line, sizeof(line), "[%s][%s][%s] %s",
                  ts, LevelName(level), (tag && tag[0]) ? tag : "core", msg);

    std::lock_guard<std::mutex> lock(s_mutex);
    WriteLineLocked(line);
}

void Logger::LogRaw(const char* fmt, ...) {
    char msg[2048];
    va_list args;
    va_start(args, fmt);
    std::vsnprintf(msg, sizeof(msg), fmt ? fmt : "", args);
    va_end(args);

    std::lock_guard<std::mutex> lock(s_mutex);
    WriteLineLocked(msg);
}

} // namespace outlast
