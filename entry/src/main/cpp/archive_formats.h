#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace harmonygal {

enum class ArchiveFormat {
    UNKNOWN,
    KIRIKIRI_XP3,
    RENPY_RPA,
    ONSCRIPTER_NSA,
    ARTEMIS_PFS,
    BGI_ARC
};

struct Xp3Segment {
    uint64_t offset = 0;
    uint64_t originalSize = 0;
    uint64_t packedSize = 0;
    bool compressed = false;
};

struct ArchiveEntry {
    std::string path;
    uint64_t offset = 0;
    uint64_t packedSize = 0;
    uint64_t originalSize = 0;
    uint32_t flags = 0;
    uint32_t adler32 = 0;
    bool compressed = false;
    std::string prefixBytes; // Used by Ren'Py RPA v3 inline prefix
    std::vector<Xp3Segment> segments; // Multi-segment Kirikiri XP3 storage
};

struct ArchiveIndex {
    ArchiveFormat format = ArchiveFormat::UNKNOWN;
    std::string archivePath;
    std::vector<ArchiveEntry> entries;
    std::string error;
};

class ArchiveReader {
public:
    static ArchiveFormat DetectFormat(const std::string& filePath);
    static ArchiveIndex ReadIndex(const std::string& filePath);
    static std::vector<uint8_t> ExtractEntry(const std::string& filePath, const std::string& entryPath);
    static int ExtractAll(const std::string& filePath, const std::string& outputDir);
    static std::string IndexToJson(const ArchiveIndex& idx);
    static void ClearCache();
    static std::vector<uint8_t> DecodeTlgToBmp(const uint8_t* data, size_t len);
    static std::string ParsePsbScenarioToKag(const uint8_t* data, size_t len);
    static std::string ParseRpycScenarioToRpy(const uint8_t* data, size_t len);
    static std::string DecodeNscriptDat(const uint8_t* data, size_t len);
    static std::string DecodeTextAuto(const uint8_t* data, size_t len);
    static std::string InspectPeExecutable(const std::string& filePath);
};

} // namespace harmonygal
