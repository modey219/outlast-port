#include "platform/ios_paths.h"

#include "core/logger.h"

#include <sys/stat.h>
#include <errno.h>
#include <string.h>
#include <cstdlib>

#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif

#if defined(__APPLE__) && (defined(TARGET_OS_IPHONE) && TARGET_OS_IPHONE)
#import <Foundation/Foundation.h>
#endif

namespace outlast {
namespace platform {

std::string GetDocumentsPath() {
#if defined(__APPLE__) && (defined(TARGET_OS_IPHONE) && TARGET_OS_IPHONE)
    @autoreleasepool {
        NSArray<NSString*>* paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        if (paths.count > 0) {
            NSString* docs = paths.firstObject;
            if (docs) {
                return std::string([docs fileSystemRepresentation]);
            }
        }
    }
    // Fallback: should not happen on iOS.
    return std::string(".");
#else
    // Desktop/CI fallback for running the inspector tool.
    const char* env = std::getenv("OUTLAST_DOCUMENTS");
    if (env && env[0] != '\0') {
        return std::string(env);
    }
    return std::string(".");
#endif
}

std::string GetDocumentsFilePath(const char* relative) {
    std::string base = GetDocumentsPath();
    if (!relative || relative[0] == '\0') {
        return base;
    }
    if (!base.empty() && base.back() == '/') {
        return base + relative;
    }
    return base + "/" + relative;
}

bool EnsureDirectory(const std::string& path) {
    if (path.empty()) return false;
    std::string cur;
    cur.reserve(path.size());
    for (size_t i = 0; i < path.size(); ++i) {
        char c = path[i];
        cur.push_back(c);
        if (c == '/' || i == path.size() - 1) {
            if (cur.size() == 1 && cur[0] == '/') continue;
            struct stat st;
            if (stat(cur.c_str(), &st) == 0) {
                if (!S_ISDIR(st.st_mode)) {
                    OL_LOGE("platform", "Path exists but is not a directory: %s", cur.c_str());
                    return false;
                }
            } else {
                if (mkdir(cur.c_str(), 0755) != 0 && errno != EEXIST) {
                    OL_LOGE("platform", "mkdir failed for %s: %s", cur.c_str(), strerror(errno));
                    return false;
                }
            }
        }
    }
    return true;
}

bool FileExists(const std::string& path) {
    struct stat st;
    return stat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode);
}

unsigned long long FileSize(const std::string& path) {
    struct stat st;
    if (stat(path.c_str(), &st) != 0) return 0;
    if (!S_ISREG(st.st_mode)) return 0;
    return static_cast<unsigned long long>(st.st_size);
}

} // namespace platform
} // namespace outlast
