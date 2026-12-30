#include "core/logger.h"
#include "loader/binary_inspector.h"
#include "platform/ios_paths.h"

#include <cstdio>
#include <string>
#include <vector>

namespace outlast {
namespace loader {

static void LogReportSummary(const ScanReport& report) {
    OL_LOGI("loader", "Scan root: %s", report.rootPath.c_str());
    OL_LOGI("loader", "Total files: %zu", report.binaries.size());
    OL_LOGI("loader", "Total bytes: %llu", static_cast<unsigned long long>(report.totalBytes));

    for (const auto& w : report.warnings) {
        OL_LOGW("loader", "Warning: %s", w.c_str());
    }

    // Log per-file lines (compact). Full details go to the report file.
    for (const auto& b : report.binaries) {
        std::string depsSuffix = b.dependencies.empty()
            ? std::string()
            : (" | deps=" + std::to_string(b.dependencies.size()));
        OL_LOGI("loader", "[%s] %s | %llu bytes | arch=%s%s",
                FormatName(b.format),
                b.fileName.c_str(),
                static_cast<unsigned long long>(b.sizeBytes),
                b.arch.empty() ? "-" : b.arch.c_str(),
                depsSuffix.c_str());
        // Log dependencies explicitly for PE/ELF/Mach-O to help porting.
        for (const auto& dep : b.dependencies) {
            OL_LOGI("loader", "  dep: %s -> %s", b.fileName.c_str(), dep.c_str());
        }
        if (!b.note.empty()) {
            OL_LOGI("loader", "  note: %s", b.note.c_str());
        }
    }
}

int RunInspector(const std::string& documentsRoot, const InspectorOptions& options) {
    std::string scanRoot = documentsRoot;
    if (!options.gameSubdir.empty()) {
        // If absolute, use as-is; otherwise join under Documents.
        if (options.gameSubdir[0] == '/' || (options.gameSubdir.size() > 1 && options.gameSubdir[1] == ':')) {
            scanRoot = options.gameSubdir;
        } else {
            scanRoot = platform::GetDocumentsFilePath(options.gameSubdir.c_str());
        }
    }

    OL_LOGI("loader", "=== Outlast Port Phase 1 Inspector ===");
    OL_LOGI("loader", "Documents root: %s", documentsRoot.c_str());
    OL_LOGI("loader", "Requested scan root: %s", scanRoot.c_str());
    OL_LOGI("loader", "Max depth: %d", options.maxDepth);
    OL_LOGI("loader", "Target source: PC (Windows) build preferred; Switch/Android supported for analysis");

    // Ensure scan root exists; if not, create a helper folder and report.
    if (!platform::FileExists(scanRoot)) {
        // FileExists returns false for dirs; check via scan which will warn. Create hint directory.
        platform::EnsureDirectory(scanRoot);
    }

    ScanReport report = ScanGameDirectory(scanRoot, options.maxDepth);
    LogReportSummary(report);

    const std::string reportPath = platform::GetDocumentsFilePath("outlast_inspector_report.txt");
    if (!WriteReportToFile(report, reportPath)) {
        OL_LOGE("loader", "Failed to write inspector report to %s", reportPath.c_str());
        return 2;
    }

    // Also write a machine-friendly summary line.
    OL_LOGI("loader", "Inspector finished. report=%s log=%s", reportPath.c_str(), Logger::GetLogPath());

    // Return non-zero if nothing was found, to make CI/manual runs obvious.
    if (report.binaries.empty()) {
        OL_LOGW("loader", "No files found in scan root. Place Outlast PC game files under: %s", scanRoot.c_str());
        OL_LOGW("loader", "Expected layout example: <Documents>/Outlast/Binaries/Win64/OLGame.exe and <Documents>/Outlast/OLGame/CookedPCConsole/...");
        return 1;
    }
    return 0;
}

int RunInspector(const std::string& documentsRoot, const std::string& gameSubdir) {
    InspectorOptions opt;
    opt.gameSubdir = gameSubdir;
    opt.maxDepth = 5;
    opt.scanDocumentsRootFallback = false;
    return RunInspector(documentsRoot, opt);
}

} // namespace loader
} // namespace outlast

// Standalone entry point for desktop/CI testing.
#if !defined(OUTLAST_IOS_APP)
int main(int argc, char** argv) {
    std::string gameSubdir = "Outlast";
    if (argc > 1 && argv[1] && argv[1][0] != '\0') {
        gameSubdir = argv[1];
    }

    const std::string docs = outlast::platform::GetDocumentsPath();
    outlast::platform::EnsureDirectory(docs);
    const std::string logPath = outlast::platform::GetDocumentsFilePath("outlast_port.log");
    outlast::Logger::Init(logPath.c_str());

    int rc = outlast::loader::RunInspector(docs, gameSubdir);
    outlast::Logger::Shutdown();
    return rc;
}
#endif
