#include "loader/binary_inspector.h"

#include "core/logger.h"
#include "platform/ios_paths.h"

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cstring>
#include <cstddef>
#include <fstream>
#include <sys/stat.h>
#if defined(_WIN32)
#include <windows.h>
#else
#include <dirent.h>
#endif

namespace outlast {
namespace loader {

namespace {

struct MachHeader64 {
    uint32_t magic;
    uint32_t cputype;
    uint32_t cpusubtype;
    uint32_t filetype;
    uint32_t ncmds;
    uint32_t sizeofcmds;
    uint32_t flags;
    uint32_t reserved;
};

struct MachHeader32 {
    uint32_t magic;
    uint32_t cputype;
    uint32_t cpusubtype;
    uint32_t filetype;
    uint32_t ncmds;
    uint32_t sizeofcmds;
    uint32_t flags;
};

struct LoadCommand {
    uint32_t cmd;
    uint32_t cmdsize;
};

struct FatHeader {
    uint32_t magic;
    uint32_t nfat_arch;
};

struct FatArch {
    uint32_t cputype;
    uint32_t cpusubtype;
    uint32_t offset;
    uint32_t size;
    uint32_t align;
};

static constexpr uint32_t MH_MAGIC_64 = 0xFEEDFACF;
static constexpr uint32_t MH_CIGAM_64 = 0xCFFAEDFE;
static constexpr uint32_t MH_MAGIC    = 0xFEEDFACE;
static constexpr uint32_t MH_CIGAM    = 0xCEFAEDFE;
static constexpr uint32_t FAT_MAGIC   = 0xCAFEBABE;
static constexpr uint32_t FAT_CIGAM   = 0xBEBAFECA;
static constexpr uint32_t FAT_MAGIC_64= 0xCAFEBABF;
static constexpr uint32_t FAT_CIGAM_64= 0xBFBAFECA;

static constexpr uint32_t LC_SEGMENT_64 = 0x19;
static constexpr uint32_t LC_SYMTAB     = 0x2;
static constexpr uint32_t LC_LOAD_DYLIB = 0xC;
static constexpr uint32_t LC_ID_DYLIB   = 0xD;
static constexpr uint32_t LC_REEXPORT_DYLIB = 0x8000001F;
static constexpr uint32_t LC_LOAD_WEAK_DYLIB = 0x80000018;

static constexpr uint32_t CPU_TYPE_ARM64  = 0x0100000C;
static constexpr uint32_t CPU_TYPE_ARM    = 0x0000000C;
static constexpr uint32_t CPU_TYPE_X86_64 = 0x01000007;
static constexpr uint32_t CPU_TYPE_X86    = 0x00000007;

static uint32_t Swap32(uint32_t v) {
    return ((v & 0xFF000000u) >> 24) |
           ((v & 0x00FF0000u) >> 8)  |
           ((v & 0x0000FF00u) << 8)  |
           ((v & 0x000000FFu) << 24);
}

static uint16_t ReadU16(const unsigned char* p, bool le) {
    if (le) return static_cast<uint16_t>(p[0] | (p[1] << 8));
    return static_cast<uint16_t>((p[0] << 8) | p[1]);
}

static uint32_t ReadU32(const unsigned char* p, bool le) {
    if (le) {
        return static_cast<uint32_t>(p[0] | (p[1] << 8) | (p[2] << 16) | (p[3] << 24));
    }
    return static_cast<uint32_t>((p[0] << 24) | (p[1] << 16) | (p[2] << 8) | p[3]);
}

static uint64_t ReadU64(const unsigned char* p, bool le) {
    uint64_t lo = ReadU32(p, le);
    uint64_t hi = ReadU32(p + 4, le);
    return le ? (lo | (hi << 32)) : ((lo << 32) | hi);
}

static std::string CpuName(uint32_t cputype) {
    switch (cputype) {
        case CPU_TYPE_ARM64: return "arm64";
        case CPU_TYPE_ARM: return "arm";
        case CPU_TYPE_X86_64: return "x86_64";
        case CPU_TYPE_X86: return "x86";
        default: {
            char buf[32];
            std::snprintf(buf, sizeof(buf), "cputype_%u", cputype);
            return std::string(buf);
        }
    }
}

static std::string Basename(const std::string& path) {
    size_t pos = path.find_last_of("/\\");
    if (pos == std::string::npos) return path;
    return path.substr(pos + 1);
}

static size_t SafeStrnLen(const char* s, size_t maxLen) {
    size_t n = 0;
    while (n < maxLen && s[n] != '\0') ++n;
    return n;
}

static std::string LowerExt(const std::string& name) {
    size_t dot = name.find_last_of('.');
    if (dot == std::string::npos) return "";
    std::string ext = name.substr(dot + 1);
    for (char& c : ext) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return ext;
}

static bool IsProbablyTextContainerExt(const std::string& ext) {
    return ext == "txt" || ext == "ini" || ext == "log" || ext == "md" || ext == "json" || ext == "xml";
}

static void ParseMachOCommands(std::ifstream& f, uint64_t baseOffset, uint32_t ncmds, uint32_t sizeofcmds, bool swap, bool is64,
                               std::vector<std::string>& deps, std::string& note) {
    (void)is64;
    uint64_t offset = baseOffset + (is64 ? sizeof(MachHeader64) : sizeof(MachHeader32));
    // Guard against corrupt headers.
    if (sizeofcmds > 32 * 1024 * 1024) {
        note = "sizeofcmds too large, skipping load commands";
        return;
    }
    std::vector<unsigned char> buf(sizeofcmds);
    f.seekg(static_cast<std::streamoff>(offset), std::ios::beg);
    f.read(reinterpret_cast<char*>(buf.data()), buf.size());
    if (static_cast<size_t>(f.gcount()) != buf.size()) {
        note = "failed to read load commands";
        return;
    }
    uint32_t cursor = 0;

    // Re-parse cleanly with explicit endianness.
    deps.clear();
    // Determine endianness: if swap==true, fields are byte-swapped relative to host LE reading. We'll just use swap-aware reads.
    // For simplicity, read raw and swap when swap==true.
    auto U32 = [&](size_t pos) -> uint32_t {
        if (pos + 4 > buf.size()) return 0;
        uint32_t v = ReadU32(buf.data() + pos, true); // read little-endian bytes
        return swap ? Swap32(v) : v;
    };

    cursor = 0;
    for (uint32_t i = 0; i < ncmds && cursor + 8 <= buf.size(); ++i) {
        uint32_t cmd = U32(cursor);
        uint32_t cmdsize = U32(cursor + 4);
        if (cmdsize < 8 || cursor + cmdsize > buf.size()) {
            note = "truncated load command";
            break;
        }
        if (cmd == LC_LOAD_DYLIB || cmd == LC_ID_DYLIB || cmd == LC_REEXPORT_DYLIB || cmd == LC_LOAD_WEAK_DYLIB) {
            uint32_t nameOffset = U32(cursor + 8); // dylib_command.name.offset
            if (nameOffset >= 8 && nameOffset < cmdsize) {
                size_t start = cursor + nameOffset;
                size_t end = cursor + cmdsize;
                size_t len = 0;
                while (start + len < end && buf[start + len] != '\0') len++;
                if (len > 0) {
                    deps.emplace_back(reinterpret_cast<const char*>(buf.data() + start), len);
                }
            }
        }
        cursor += cmdsize;
    }
}

static bool ParseMachO(std::ifstream& f, uint64_t baseOffset, BinaryReport& out) {
    unsigned char hdrBuf[32];
    f.seekg(static_cast<std::streamoff>(baseOffset), std::ios::beg);
    f.read(reinterpret_cast<char*>(hdrBuf), sizeof(hdrBuf));
    if (f.gcount() < 28) return false;

    uint32_t magicLE = ReadU32(hdrBuf, true);
    uint32_t magicBE = ReadU32(hdrBuf, false);

    bool is64 = false;
    bool swap = false; // swap relative to little-endian read
    if (magicLE == MH_MAGIC_64) { is64 = true; swap = false; }
    else if (magicBE == MH_MAGIC_64) { is64 = true; swap = true; }
    else if (magicLE == MH_MAGIC) { is64 = false; swap = false; }
    else if (magicBE == MH_MAGIC) { is64 = false; swap = true; }
    else return false;

    auto U32 = [&](size_t pos) -> uint32_t {
        uint32_t v = ReadU32(hdrBuf + pos, true);
        return swap ? Swap32(v) : v;
    };

    uint32_t cputype = U32(4);
    uint32_t ncmds = U32(16);
    uint32_t sizeofcmds = U32(20);

    out.format = BinaryFormat::MachO64;
    out.arch = CpuName(cputype);

    std::string note;
    ParseMachOCommands(f, baseOffset, ncmds, sizeofcmds, swap, is64, out.dependencies, note);
    if (!note.empty()) out.note = note;
    return true;
}

static bool ParseFat(std::ifstream& f, BinaryReport& out) {
    unsigned char hdr[8];
    f.seekg(0, std::ios::beg);
    f.read(reinterpret_cast<char*>(hdr), sizeof(hdr));
    if (f.gcount() < 8) return false;
    uint32_t magic = ReadU32(hdr, false); // fat headers are big-endian
    bool isFat64 = false;
    if (magic == FAT_MAGIC || magic == FAT_CIGAM) isFat64 = false;
    else if (magic == FAT_MAGIC_64 || magic == FAT_CIGAM_64) isFat64 = true;
    else return false;

    uint32_t nfat = ReadU32(hdr + 4, false);
    if (nfat == 0 || nfat > 64) return false;

    out.format = BinaryFormat::MachOUniversal;
    out.arch = "universal";

    // Read fat_arch entries (32-bit form) to find an arm64 slice.
    size_t entrySize = isFat64 ? 32 : 20;
    std::vector<unsigned char> table(nfat * entrySize);
    f.read(reinterpret_cast<char*>(table.data()), static_cast<std::streamsize>(table.size()));
    if (static_cast<size_t>(f.gcount()) != table.size()) {
        out.note = "failed to read fat arch table";
        return true;
    }

    struct Slice { uint32_t cputype; uint64_t offset; uint64_t size; };
    std::vector<Slice> slices;
    for (uint32_t i = 0; i < nfat; ++i) {
        const unsigned char* e = table.data() + i * entrySize;
        Slice s{};
        s.cputype = ReadU32(e + 0, false);
        if (isFat64) {
            s.offset = ReadU64(e + 8, false);
            s.size = ReadU64(e + 16, false);
        } else {
            s.offset = ReadU32(e + 8, false);
            s.size = ReadU32(e + 12, false);
        }
        slices.push_back(s);
    }

    // Prefer arm64 slice for our target.
    const Slice* chosen = nullptr;
    for (const auto& s : slices) {
        if (s.cputype == CPU_TYPE_ARM64) { chosen = &s; break; }
    }
    if (!chosen && !slices.empty()) chosen = &slices[0];

    std::string archList;
    for (size_t i = 0; i < slices.size(); ++i) {
        if (i) archList += ",";
        archList += CpuName(slices[i].cputype);
    }
    out.arch = "universal(" + archList + ")";

    if (chosen) {
        BinaryReport inner;
        inner.path = out.path;
        inner.fileName = out.fileName;
        inner.sizeBytes = out.sizeBytes;
        if (ParseMachO(f, chosen->offset, inner)) {
            out.dependencies = inner.dependencies;
            out.note = "fat; inspected slice " + inner.arch;
            if (!inner.note.empty()) out.note += " (" + inner.note + ")";
        } else {
            out.note = "fat; failed to parse chosen slice";
        }
    }
    return true;
}

static bool ParseElf(std::ifstream& f, BinaryReport& out) {
    unsigned char ident[16];
    f.seekg(0, std::ios::beg);
    f.read(reinterpret_cast<char*>(ident), sizeof(ident));
    if (f.gcount() < 16) return false;
    if (!(ident[0] == 0x7f && ident[1] == 'E' && ident[2] == 'L' && ident[3] == 'F')) return false;

    bool is64 = ident[4] == 2;
    bool le = ident[5] == 1; // 1=little, 2=big
    out.format = is64 ? BinaryFormat::Elf64 : BinaryFormat::Elf32;

    // Read e_machine from header.
    if (is64) {
        unsigned char hdr[64];
        f.seekg(0, std::ios::beg);
        f.read(reinterpret_cast<char*>(hdr), sizeof(hdr));
        if (f.gcount() < 64) { out.note = "truncated ELF64 header"; return true; }
        uint16_t machine = ReadU16(hdr + 18, le);
        uint64_t phoff = ReadU64(hdr + 32, le);
        uint16_t phentsize = ReadU16(hdr + 54, le);
        uint16_t phnum = ReadU16(hdr + 56, le);
        if (machine == 183) out.arch = "aarch64";
        else if (machine == 40) out.arch = "arm";
        else if (machine == 62) out.arch = "x86_64";
        else if (machine == 3) out.arch = "x86";
        else { char b[32]; std::snprintf(b, sizeof(b), "machine_%u", machine); out.arch = b; }

        // Walk PT_DYNAMIC to find DT_NEEDED.
        for (uint16_t i = 0; i < phnum; ++i) {
            uint64_t off = phoff + static_cast<uint64_t>(i) * phentsize;
            unsigned char ph[56];
            f.seekg(static_cast<std::streamoff>(off), std::ios::beg);
            f.read(reinterpret_cast<char*>(ph), sizeof(ph));
            if (f.gcount() < 56) continue;
            uint32_t ptype = ReadU32(ph + 0, le);
            uint64_t p_offset = ReadU64(ph + 8, le);
            uint64_t p_filesz = ReadU64(ph + 32, le);
            const uint32_t PT_DYNAMIC = 2;
            if (ptype != PT_DYNAMIC || p_filesz == 0 || p_filesz > 16 * 1024 * 1024) continue;

            std::vector<unsigned char> dyn(p_filesz);
            f.seekg(static_cast<std::streamoff>(p_offset), std::ios::beg);
            f.read(reinterpret_cast<char*>(dyn.data()), dyn.size());
            if (static_cast<size_t>(f.gcount()) != dyn.size()) break;

            uint64_t strtab = 0;
            uint64_t strsz = 0;
            const int64_t DT_NULL = 0;
            const int64_t DT_NEEDED = 1;
            const int64_t DT_STRTAB = 5;
            const int64_t DT_STRSZ = 10;
            // First pass: locate strtab/strsz.
            for (size_t j = 0; j + 16 <= dyn.size(); j += 16) {
                int64_t tag = static_cast<int64_t>(ReadU64(dyn.data() + j, le));
                uint64_t val = ReadU64(dyn.data() + j + 8, le);
                if (tag == DT_NULL) break;
                if (tag == DT_STRTAB) strtab = val;
                if (tag == DT_STRSZ) strsz = val;
            }
            // We need to map vaddr strtab to file offset. Simple heuristic: scan program headers for a LOAD containing strtab.
            uint64_t strtabFileOff = 0;
            bool strtabMapped = false;
            for (uint16_t k = 0; k < phnum; ++k) {
                uint64_t off2 = phoff + static_cast<uint64_t>(k) * phentsize;
                unsigned char ph2[56];
                f.seekg(static_cast<std::streamoff>(off2), std::ios::beg);
                f.read(reinterpret_cast<char*>(ph2), sizeof(ph2));
                if (f.gcount() < 56) continue;
                uint32_t ptype2 = ReadU32(ph2 + 0, le);
                const uint32_t PT_LOAD = 1;
                if (ptype2 != PT_LOAD) continue;
                uint64_t p_offset2 = ReadU64(ph2 + 8, le);
                uint64_t p_vaddr2 = ReadU64(ph2 + 16, le);
                uint64_t p_filesz2 = ReadU64(ph2 + 32, le);
                if (strtab >= p_vaddr2 && strtab < p_vaddr2 + p_filesz2) {
                    strtabFileOff = p_offset2 + (strtab - p_vaddr2);
                    strtabMapped = true;
                    break;
                }
            }
            std::vector<char> strtabBuf;
            if (strtabMapped && strsz > 0 && strsz < 4 * 1024 * 1024) {
                strtabBuf.assign(strsz, '\0');
                f.seekg(static_cast<std::streamoff>(strtabFileOff), std::ios::beg);
                f.read(strtabBuf.data(), static_cast<std::streamsize>(strsz));
            }
            // Second pass: DT_NEEDED.
            for (size_t j = 0; j + 16 <= dyn.size(); j += 16) {
                int64_t tag = static_cast<int64_t>(ReadU64(dyn.data() + j, le));
                uint64_t val = ReadU64(dyn.data() + j + 8, le);
                if (tag == DT_NULL) break;
                if (tag == DT_NEEDED) {
                    if (!strtabBuf.empty() && val < strtabBuf.size()) {
                        size_t maxLen = strtabBuf.size() - static_cast<size_t>(val);
                        size_t len = strnlen(strtabBuf.data() + val, maxLen);
                        out.dependencies.emplace_back(strtabBuf.data() + val, len);
                    } else {
                        char b[64]; std::snprintf(b, sizeof(b), "DT_NEEDED@0x%llx", (unsigned long long)val);
                        out.dependencies.emplace_back(b);
                    }
                }
            }
            break; // only first PT_DYNAMIC
        }
    } else {
        unsigned char hdr[52];
        f.seekg(0, std::ios::beg);
        f.read(reinterpret_cast<char*>(hdr), sizeof(hdr));
        if (f.gcount() < 52) { out.note = "truncated ELF32 header"; return true; }
        uint16_t machine = ReadU16(hdr + 18, le);
        if (machine == 40) out.arch = "arm";
        else if (machine == 3) out.arch = "x86";
        else { char b[32]; std::snprintf(b, sizeof(b), "machine_%u", machine); out.arch = b; }
        out.note = "ELF32 DT_NEEDED parsing skipped (ARM32 Android use-case: report header only)";
    }
    return true;
}

static bool ParseSwitchNRO(std::ifstream& f, BinaryReport& out) {
    unsigned char buf[0x40];
    f.seekg(0, std::ios::beg);
    f.read(reinterpret_cast<char*>(buf), sizeof(buf));
    if (f.gcount() < 0x20) return false;
    // NRO0 at offset 0x10
    if (!(buf[0x10] == 'N' && buf[0x11] == 'R' && buf[0x12] == 'O' && buf[0x13] == '0')) return false;
    out.format = BinaryFormat::NRO;
    out.arch = "aarch64";
    out.note = "Nintendo Switch NRO (homebrew-style header). Needs NSO/NCA extraction for retail titles.";
    return true;
}

static bool ParseSwitchNSO(std::ifstream& f, BinaryReport& out) {
    unsigned char buf[0x20];
    f.seekg(0, std::ios::beg);
    f.read(reinterpret_cast<char*>(buf), sizeof(buf));
    if (f.gcount() < 4) return false;
    if (!(buf[0] == 'N' && buf[1] == 'S' && buf[2] == 'O' && buf[3] == '0')) return false;
    out.format = BinaryFormat::NSO;
    out.arch = "aarch64";
    out.note = "Nintendo Switch NSO. Symbols not parsed in this phase (compressed/encrypted segments possible).";
    return true;
}

static bool ParseSwitchNCA(std::ifstream& f, BinaryReport& out) {
    // NCA has magic at 0x200: "NCA3" / "NCA2" etc, but file often starts encrypted.
    // We do a lightweight heuristic: look for "NCA" at 0x200.
    unsigned char buf[0x204];
    f.seekg(0, std::ios::beg);
    f.read(reinterpret_cast<char*>(buf), sizeof(buf));
    if (f.gcount() < 0x204) return false;
    if (buf[0x200] == 'N' && buf[0x201] == 'C' && buf[0x202] == 'A') {
        out.format = BinaryFormat::NCA;
        out.arch = "aarch64";
        out.note = "Nintendo Switch NCA container. Requires title keys / extraction for inner NSO/ROMFS.";
        return true;
    }
    return false;
}

static bool DetectContainerByExt(BinaryReport& out, const std::string& ext) {
    if (ext == "pak") { out.format = BinaryFormat::PAK; out.note = "UE3/Unreal package (cooked). Asset/index parsing not implemented in phase 1."; return true; }
    if (ext == "upk") { out.format = BinaryFormat::UPK; out.note = "UE3 cooked package. Asset/index parsing not implemented in phase 1."; return true; }
    if (ext == "ut3" || ext == "umap" || ext == "udk" || ext == "ut2") { out.format = BinaryFormat::UPK; out.note = "UE3 map/package file."; return true; }
    if (ext == "obb") { out.format = BinaryFormat::OBB; out.note = "Android OBB container (zip-like in many titles)."; return true; }
    if (ext == "zip") { out.format = BinaryFormat::ZIP; out.note = "ZIP container."; return true; }
    if (ext == "tfc") { out.note = "UE3 texture file cache (TFC)."; return false; }
    if (ext == "bik" || ext == "bink") { out.note = "Bink video."; return false; }
    return false;
}

static std::string PEMachineName(uint16_t machine) {
    switch (machine) {
        case 0x014c: return "x86 (i386)";
        case 0x8664: return "x86_64 (AMD64)";
        case 0x01c0: return "arm";
        case 0xAA64: return "arm64 (AArch64)";
        default: {
            char b[32]; std::snprintf(b, sizeof(b), "machine_0x%04x", machine); return std::string(b);
        }
    }
}

static bool ParsePE(std::ifstream& f, BinaryReport& out) {
    unsigned char dos[64];
    f.seekg(0, std::ios::beg);
    f.read(reinterpret_cast<char*>(dos), sizeof(dos));
    if (f.gcount() < 64) return false;
    if (!(dos[0] == 'M' && dos[1] == 'Z')) return false;

    uint32_t peOff = ReadU32(dos + 0x3C, true);
    if (peOff > 16 * 1024 * 1024) { out.note = "MZ header but PE offset too large"; return false; }

    unsigned char sig[4];
    f.seekg(static_cast<std::streamoff>(peOff), std::ios::beg);
    f.read(reinterpret_cast<char*>(sig), 4);
    if (f.gcount() < 4 || !(sig[0] == 'P' && sig[1] == 'E' && sig[2] == 0 && sig[3] == 0)) {
        return false; // MZ but not PE
    }

    unsigned char coff[20];
    f.read(reinterpret_cast<char*>(coff), sizeof(coff));
    if (f.gcount() < 20) { out.note = "truncated COFF header"; return true; }

    uint16_t machine = ReadU16(coff + 0, true);
    uint16_t numSections = ReadU16(coff + 2, true);
    uint16_t optSize = ReadU16(coff + 16, true);

    std::vector<unsigned char> opt(optSize);
    if (optSize > 0) {
        f.read(reinterpret_cast<char*>(opt.data()), optSize);
        if (static_cast<size_t>(f.gcount()) != opt.size()) { out.note = "truncated PE optional header"; return true; }
    }

    bool is64 = false;
    if (optSize >= 2) {
        uint16_t magic = ReadU16(opt.data(), true);
        if (magic == 0x20b) is64 = true;
        else if (magic == 0x10b) is64 = false;
    }

    out.format = is64 ? BinaryFormat::PE64 : BinaryFormat::PE32;
    out.arch = PEMachineName(machine);

    uint32_t ddOffset = is64 ? 112 : 96;
    uint32_t importRVA = 0;
    uint32_t importSize = 0;
    uint32_t exportRVA = 0;
    uint32_t exportSize = 0;
    if (optSize >= ddOffset + 16) {
        exportRVA = ReadU32(opt.data() + ddOffset + 0, true);
        exportSize = ReadU32(opt.data() + ddOffset + 4, true);
        importRVA = ReadU32(opt.data() + ddOffset + 8, true);
        importSize = ReadU32(opt.data() + ddOffset + 12, true);
    }

    struct Sec { uint32_t va; uint32_t vsize; uint32_t rawPtr; uint32_t rawSize; };
    std::vector<Sec> sections;
    uint64_t secTableOff = static_cast<uint64_t>(peOff) + 4 + 20 + optSize;
    for (uint16_t i = 0; i < numSections; ++i) {
        unsigned char sh[40];
        f.seekg(static_cast<std::streamoff>(secTableOff + i * 40), std::ios::beg);
        f.read(reinterpret_cast<char*>(sh), sizeof(sh));
        if (f.gcount() < 40) break;
        Sec s;
        s.vsize = ReadU32(sh + 8, true);
        s.va = ReadU32(sh + 12, true);
        s.rawSize = ReadU32(sh + 16, true);
        s.rawPtr = ReadU32(sh + 20, true);
        sections.push_back(s);
    }

    auto rvaToOff = [&](uint32_t rva, uint64_t& offOut) -> bool {
        for (const auto& s : sections) {
            uint32_t span = s.vsize > s.rawSize ? s.vsize : s.rawSize;
            if (rva >= s.va && rva < s.va + span) {
                uint32_t delta = rva - s.va;
                if (delta >= s.rawSize) return false;
                offOut = static_cast<uint64_t>(s.rawPtr) + delta;
                return true;
            }
        }
        return false;
    };

    if (importRVA != 0 && importSize != 0) {
        uint64_t impOff = 0;
        if (rvaToOff(importRVA, impOff)) {
            std::vector<unsigned char> impDir(importSize);
            f.seekg(static_cast<std::streamoff>(impOff), std::ios::beg);
            f.read(reinterpret_cast<char*>(impDir.data()), impDir.size());
            std::streamsize got = f.gcount();
            for (size_t i = 0; i + 20 <= static_cast<size_t>(got); i += 20) {
                uint32_t nameRVA = ReadU32(impDir.data() + i + 12, true);
                uint32_t origFirstThunk = ReadU32(impDir.data() + i + 0, true);
                uint32_t firstThunk = ReadU32(impDir.data() + i + 16, true);
                if (nameRVA == 0 && origFirstThunk == 0 && firstThunk == 0) break;
                if (nameRVA == 0) continue;
                uint64_t nameOff = 0;
                if (rvaToOff(nameRVA, nameOff)) {
                    char nameBuf[256];
                    f.seekg(static_cast<std::streamoff>(nameOff), std::ios::beg);
                    f.read(nameBuf, sizeof(nameBuf) - 1);
                    std::streamsize ng = f.gcount();
                    if (ng > 0) {
                        nameBuf[ng] = '\0';
                        size_t len = SafeStrnLen(nameBuf, static_cast<size_t>(ng));
                        if (len > 0) out.dependencies.emplace_back(nameBuf, len);
                    }
                }
            }
        } else {
            out.note = "could not map import RVA to file offset";
        }
    }

    if (exportRVA != 0 && exportSize != 0) {
        char b[128];
        std::snprintf(b, sizeof(b), "Exports present (RVA=0x%x size=%u).", exportRVA, exportSize);
        if (!out.note.empty()) out.note += " ";
        out.note += b;
    }

    return true;
}

static void DetectBySignature(std::ifstream& f, BinaryReport& out) {
    unsigned char magic[8] = {0};
    f.seekg(0, std::ios::beg);
    f.read(reinterpret_cast<char*>(magic), sizeof(magic));
    std::streamsize n = f.gcount();
    if (n < 4) return;

    // Fat/universal Mach-O
    uint32_t be = ReadU32(magic, false);
    if (be == FAT_MAGIC || be == FAT_CIGAM || be == FAT_MAGIC_64 || be == FAT_CIGAM_64) {
        ParseFat(f, out);
        return;
    }

    // Mach-O thin
    uint32_t le = ReadU32(magic, true);
    if (le == MH_MAGIC_64 || le == MH_MAGIC || be == MH_MAGIC_64 || be == MH_MAGIC) {
        ParseMachO(f, 0, out);
        return;
    }

    // PE (MZ)
    if (magic[0] == 'M' && magic[1] == 'Z') {
        ParsePE(f, out);
        return;
    }

    // ELF
    if (magic[0] == 0x7f && magic[1] == 'E' && magic[2] == 'L' && magic[3] == 'F') {
        ParseElf(f, out);
        return;
    }

    // NSO
    if (magic[0] == 'N' && magic[1] == 'S' && magic[2] == 'O' && magic[3] == '0') {
        ParseSwitchNSO(f, out);
        return;
    }

    // NRO (magic at 0x10, checked inside)
    if (ParseSwitchNRO(f, out)) return;

    // NCA
    if (ParseSwitchNCA(f, out)) return;

    // ZIP / OBB
    if (magic[0] == 'P' && magic[1] == 'K' && magic[2] == 0x03 && magic[3] == 0x04) {
        out.format = BinaryFormat::ZIP;
        out.note = "ZIP signature (could also be APK/OBB).";
        return;
    }
}

} // namespace

const char* FormatName(BinaryFormat fmt) {
    switch (fmt) {
        case BinaryFormat::PE32: return "PE32 (Windows x86/x64)";
        case BinaryFormat::PE64: return "PE32+ (Windows x64)";
        case BinaryFormat::MachO64: return "Mach-O 64";
        case BinaryFormat::MachOUniversal: return "Mach-O Universal";
        case BinaryFormat::Elf32: return "ELF32";
        case BinaryFormat::Elf64: return "ELF64";
        case BinaryFormat::NRO: return "Switch NRO";
        case BinaryFormat::NSO: return "Switch NSO";
        case BinaryFormat::NCA: return "Switch NCA";
        case BinaryFormat::PAK: return "UE PAK";
        case BinaryFormat::UPK: return "UE3 UPK";
        case BinaryFormat::OBB: return "Android OBB";
        case BinaryFormat::ZIP: return "ZIP";
        case BinaryFormat::Unknown: default: return "Unknown";
    }
}

BinaryReport AnalyzeFile(const std::string& path) {
    BinaryReport out;
    out.path = path;
    out.fileName = Basename(path);
    out.sizeBytes = platform::FileSize(path);
    out.format = BinaryFormat::Unknown;

    std::ifstream f(path, std::ios::binary);
    if (!f) {
        out.note = "failed to open file";
        return out;
    }

    const std::string ext = LowerExt(out.fileName);
    // Extension-based containers first (fast path).
    if (DetectContainerByExt(out, ext)) {
        // For OBB/ZIP also confirm signature if possible.
        if (out.format == BinaryFormat::OBB || out.format == BinaryFormat::ZIP) {
            unsigned char magic[4] = {0};
            f.seekg(0, std::ios::beg);
            f.read(reinterpret_cast<char*>(magic), 4);
            if (f.gcount() == 4 && !(magic[0] == 'P' && magic[1] == 'K')) {
                out.note += " (warning: missing PK zip signature)";
            }
        }
        return out;
    }

    if (IsProbablyTextContainerExt(ext)) {
        out.note = "text/metadata file";
        return out;
    }

    DetectBySignature(f, out);
    if (out.format == BinaryFormat::Unknown) {
        // Give a small hint for common UE3/Switch layout names.
        if (ext == "tfc" || ext == "tfc2") {
            out.note = "UE3 texture file cache (TFC).";
        } else if (ext == "bin" || ext.empty()) {
            out.note = "unknown binary (no recognized signature)";
        }
    }
    return out;
}

static void ScanRecursive(const std::string& root, int depth, int maxDepth, std::vector<BinaryReport>& out,
                          std::vector<std::string>& warnings, unsigned long long& totalBytes) {
    if (maxDepth >= 0 && depth > maxDepth) return;

#if defined(_WIN32)
    std::string pattern = root;
    if (!pattern.empty() && pattern.back() != '/' && pattern.back() != '\\') pattern += '/';
    pattern += "*";

    WIN32_FIND_DATAA fd;
    HANDLE hFind = FindFirstFileA(pattern.c_str(), &fd);
    if (hFind == INVALID_HANDLE_VALUE) {
        warnings.push_back("Cannot open directory: " + root);
        return;
    }
    do {
        const char* name = fd.cFileName;
        if (std::strcmp(name, ".") == 0 || std::strcmp(name, "..") == 0) continue;
        std::string full = root;
        if (!full.empty() && full.back() != '/' && full.back() != '\\') full += '/';
        full += name;

        if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
            ScanRecursive(full, depth + 1, maxDepth, out, warnings, totalBytes);
        } else {
            struct stat st;
            if (stat(full.c_str(), &st) == 0 && S_ISREG(st.st_mode)) {
                BinaryReport r = AnalyzeFile(full);
                totalBytes += r.sizeBytes;
                out.push_back(std::move(r));
            }
        }
    } while (FindNextFileA(hFind, &fd));
    FindClose(hFind);
#else
    DIR* dir = opendir(root.c_str());
    if (!dir) {
        warnings.push_back("Cannot open directory: " + root);
        return;
    }

    struct dirent* ent = nullptr;
    while ((ent = readdir(dir)) != nullptr) {
        const char* name = ent->d_name;
        if (std::strcmp(name, ".") == 0 || std::strcmp(name, "..") == 0) continue;
        std::string full = root;
        if (!full.empty() && full.back() != '/') full += "/";
        full += name;

        struct stat st;
        if (stat(full.c_str(), &st) != 0) {
            warnings.push_back("stat failed: " + full);
            continue;
        }
        if (S_ISDIR(st.st_mode)) {
            ScanRecursive(full, depth + 1, maxDepth, out, warnings, totalBytes);
        } else if (S_ISREG(st.st_mode)) {
            BinaryReport r = AnalyzeFile(full);
            totalBytes += r.sizeBytes;
            out.push_back(std::move(r));
        }
    }
    closedir(dir);
#endif
}

ScanReport ScanGameDirectory(const std::string& rootPath, int maxDepth) {
    ScanReport report;
    report.rootPath = rootPath;
    report.totalBytes = 0;

    struct stat st;
    if (stat(rootPath.c_str(), &st) != 0 || !S_ISDIR(st.st_mode)) {
        report.warnings.push_back("Root path is not a directory or does not exist: " + rootPath);
        return report;
    }
    ScanRecursive(rootPath, 0, maxDepth, report.binaries, report.warnings, report.totalBytes);

    std::sort(report.binaries.begin(), report.binaries.end(), [](const BinaryReport& a, const BinaryReport& b) {
        // Sort by format relevance then name.
        if (a.format != b.format) return static_cast<int>(a.format) < static_cast<int>(b.format);
        return a.fileName < b.fileName;
    });
    return report;
}

bool WriteReportToFile(const ScanReport& report, const std::string& outPath) {
    std::ofstream out(outPath, std::ios::out | std::ios::trunc);
    if (!out) {
        OL_LOGE("loader", "Failed to open report file for writing: %s", outPath.c_str());
        return false;
    }

    out << "Outlast Port - Phase 1 Binary Inspection Report\n";
    out << "Root: " << report.rootPath << "\n";
    out << "Total files: " << report.binaries.size() << "\n";
    out << "Total bytes: " << report.totalBytes << "\n";
    out << "\n";

    if (!report.warnings.empty()) {
        out << "Warnings:\n";
        for (const auto& w : report.warnings) {
            out << "  - " << w << "\n";
        }
        out << "\n";
    }

    // Summary by format.
    out << "Summary by format:\n";
    {
        struct Count { BinaryFormat fmt; size_t count; unsigned long long bytes; };
        std::vector<Count> counts;
        for (const auto& b : report.binaries) {
            bool found = false;
            for (auto& c : counts) { if (c.fmt == b.format) { c.count++; c.bytes += b.sizeBytes; found = true; break; } }
            if (!found) counts.push_back({b.format, 1, b.sizeBytes});
        }
        for (const auto& c : counts) {
            out << "  - " << FormatName(c.fmt) << ": " << c.count << " files, " << c.bytes << " bytes\n";
        }
    }
    out << "\n";

    out << "Files:\n";
    for (const auto& b : report.binaries) {
        out << "----------------------------------------\n";
        out << "Name: " << b.fileName << "\n";
        out << "Path: " << b.path << "\n";
        out << "Size: " << b.sizeBytes << " bytes\n";
        out << "Format: " << FormatName(b.format) << "\n";
        if (!b.arch.empty()) out << "Arch: " << b.arch << "\n";
        if (!b.note.empty()) out << "Note: " << b.note << "\n";
        if (!b.dependencies.empty()) {
            out << "Dependencies (" << b.dependencies.size() << "):\n";
            for (const auto& d : b.dependencies) {
                out << "  - " << d << "\n";
            }
        }
    }

    out << "\nEnd of report.\n";
    out.flush();
    OL_LOGI("loader", "Report written to %s (%zu files)", outPath.c_str(), report.binaries.size());
    return true;
}

} // namespace loader
} // namespace outlast
