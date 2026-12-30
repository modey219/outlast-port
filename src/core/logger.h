#pragma once

#include <cstdarg>
#include <cstddef>
#include <cstdio>
#include <mutex>

namespace outlast {

enum class LogLevel {
    Info,
    Warn,
    Error,
};

class Logger {
public:
    static void Init(const char* logFilePath);
    static void Shutdown();
    static void Log(LogLevel level, const char* tag, const char* fmt, ...);
    static void LogRaw(const char* fmt, ...);
    static const char* GetLogPath();

private:
    static void WriteLineLocked(const char* line);
    static void EnsureOpenLocked();
    static const char* LevelName(LogLevel level);

    static char s_logPath[1024];
    static FILE* s_file;
    static bool s_initialized;
    static std::mutex s_mutex;
};

#define OL_LOGI(tag, fmt, ...) ::outlast::Logger::Log(::outlast::LogLevel::Info,  (tag), (fmt), ##__VA_ARGS__)
#define OL_LOGW(tag, fmt, ...) ::outlast::Logger::Log(::outlast::LogLevel::Warn,  (tag), (fmt), ##__VA_ARGS__)
#define OL_LOGE(tag, fmt, ...) ::outlast::Logger::Log(::outlast::LogLevel::Error, (tag), (fmt), ##__VA_ARGS__)

} // namespace outlast
