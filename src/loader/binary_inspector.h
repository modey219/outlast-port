#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace outlast {
namespace loader {

enum class BinaryFormat {
    Unknown,
    PE32,
    PE64,
    MachO64,
    MachOUniversal,
    Elf32,
    Elf64,
    NRO,
    NSO,
    NCA,
    PAK,
    UPK,
    OBB,
    ZIP,
};

struct ImportInfo {
    std::string name;
};

struct BinaryReport {
    std::string path;
    std::string fileName;
    unsigned long long sizeBytes = 0;
    BinaryFormat format = BinaryFormat::Unknown;
    std::string arch;                // e.g. arm64, armv7, x86_64
    std::string note;                // parse errors / hints
    std::vector<std::string> dependencies; // LC_LOAD_DYLIB / DT_NEEDED
    std::vector<std::string> exportedSymbols; // optional, may be empty for large files
};

struct ScanReport {
    std::string rootPath;
    std::vector<BinaryReport> binaries;
    std::vector<std::string> warnings;
    unsigned long long totalBytes = 0;
};

// Scans a directory (non-recursive by default depth=1, or recursive if depth<0 / large).
ScanReport ScanGameDirectory(const std::string& rootPath, int maxDepth = 4);

// Analyze a single file path.
BinaryReport AnalyzeFile(const std::string& path);

// Write a human-readable report to the logger and to a standalone text file.
bool WriteReportToFile(const ScanReport& report, const std::string& outPath);

struct InspectorOptions {
    std::string gameSubdir = "Outlast";
    int maxDepth = 5;
    bool scanDocumentsRootFallback = true;
};

// High-level entry point: scan Documents/gameSubdir, log results, write report file.
// Returns 0 on success (files found), 1 if scan root was empty, 2 on report write failure.
int RunInspector(const std::string& documentsRoot, const InspectorOptions& options);
int RunInspector(const std::string& documentsRoot, const std::string& gameSubdir);

// Helpers exposed for tests/other modules.
const char* FormatName(BinaryFormat fmt);

} // namespace loader
} // namespace outlast
