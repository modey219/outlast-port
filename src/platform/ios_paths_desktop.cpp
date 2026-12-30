#include "platform/ios_paths.h"
#include "core/logger.h"

#include <cstdlib>
#include <sys/stat.h>
#include <errno.h>
#include <cstring>

namespace outlast {
namespace platform {

std::string GetDocumentsPath() {
    const char* env = std::getenv("OUTLAST_DOCUMENTS");
    if (env && env[0] != '\0') {
        return std::string(env);
    }
    return std::string(".");
}

std::string GetDocumentsFilePath(const char* relative) {
    std::string base = GetDocumentsPath();
    if (!relative || relative[0] == '\0') return base;
    if (!base.empty() && (base.back() == '/' || base.back() == '\\')) return base + relative;
    return base + "/" + relative;
}

bool EnsureDirectory(const std::string& path) {
    if (path.empty()) return false;
    std::string cur;
    cur.reserve(path.size());
    for (size_t i = 0; i < path.size(); ++i) {
        char c = path[i];
        cur.push_back(c);
        if (c == '/' || c == '\\' || i == path.size() - 1) {
            if (cur.size() == 1 && (cur[0] == '/' || cur[0] == '\\')) continue;
            struct stat st;
            if (stat(cur.c_str(), &st) == 0) {
                if (!(st.st_mode & S_IFDIR)) {
                    OL_LOGE("platform", "Path exists but is not a directory: %s", cur.c_str());
                    return false;
                }
            } else {
#if defined(_WIN32)
                int rc = _mkdir(cur.c_str());
#else
                int rc = mkdir(cur.c_str(), 0755);
#endif
                if (rc != 0 && errno != EEXIST) {
                    OL_LOGE("platform", "mkdir failed for %s: %s", cur.c_str(), std::strerror(errno));
                    return false;
                }
            }
        }
    }
    return true;
}

bool FileExists(const std::string& path) {
    struct stat st;
    return stat(path.c_str(), &st) == 0 && (st.st_mode & S_IFREG);
}

unsigned long long FileSize(const std::string& path) {
    struct stat st;
    if (stat(path.c_str(), &st) != 0) return 0;
    if (!(st.st_mode & S_IFREG)) return 0;
    return static_cast<unsigned long long>(st.st_size);
}

} // namespace platform
} // namespace outlast
