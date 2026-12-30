#pragma once

#include <cstddef>
#include <string>

namespace outlast {
namespace platform {

// Returns the app's Documents directory. On non-iOS platforms falls back to cwd.
std::string GetDocumentsPath();

// Returns Documents/<relative> (or just Documents if relative is empty).
std::string GetDocumentsFilePath(const char* relative);

// Ensures a directory exists (mkdir -p style). Returns true on success or if already exists.
bool EnsureDirectory(const std::string& path);

// Returns true if a file exists and is readable.
bool FileExists(const std::string& path);

// Returns file size in bytes, or 0 if unavailable.
unsigned long long FileSize(const std::string& path);

} // namespace platform
} // namespace outlast
