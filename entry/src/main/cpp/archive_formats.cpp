#include "archive_formats.h"
#include "steam_crypto.h"

#include <algorithm>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <unordered_map>
#include <variant>

namespace harmonygal {

namespace {

static const uint8_t kXp3Magic[11] = {
    0x58, 0x50, 0x33, 0x0D, 0x0A, 0x20, 0x0A, 0x1A, 0x8B, 0x67, 0x01
};

uint16_t ReadLE16(const uint8_t* p) {
    return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

uint32_t ReadLE32(const uint8_t* p) {
    return static_cast<uint32_t>(p[0]) |
           (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) |
           (static_cast<uint32_t>(p[3]) << 24);
}

uint64_t ReadLE64(const uint8_t* p) {
    uint64_t lo = ReadLE32(p);
    uint64_t hi = ReadLE32(p + 4);
    return lo | (hi << 32);
}

uint16_t ReadBE16(const uint8_t* p) {
    return (static_cast<uint16_t>(p[0]) << 8) | static_cast<uint16_t>(p[1]);
}

uint32_t ReadBE32(const uint8_t* p) {
    return (static_cast<uint32_t>(p[0]) << 24) |
           (static_cast<uint32_t>(p[1]) << 16) |
           (static_cast<uint32_t>(p[2]) << 8) |
           static_cast<uint32_t>(p[3]);
}

std::string Utf16LeToUtf8(const uint8_t* data, size_t charCount) {
    std::string out;
    out.reserve(charCount * 2);
    for (size_t i = 0; i < charCount; ++i) {
        uint16_t cp = ReadLE16(data + i * 2);
        if (cp <= 0x7F) {
            out.push_back(static_cast<char>(cp));
        } else if (cp <= 0x7FF) {
            out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else {
            out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        }
    }
    std::replace(out.begin(), out.end(), '\\', '/');
    return out;
}

std::string EscapeJson(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 8);
    for (char c : s) {
        if (c == '"') out += "\\\"";
        else if (c == '\\') out += "\\\\";
        else if (c == '\n') out += "\\n";
        else if (c == '\r') out += "\\r";
        else out.push_back(c);
    }
    return out;
}

// =========================================================================
// 1. Kirikiri2 / KirikiriZ (.xp3) Parser
// =========================================================================
ArchiveIndex ParseXp3(const std::string& filePath) {
    ArchiveIndex idx;
    idx.format = ArchiveFormat::KIRIKIRI_XP3;
    idx.archivePath = filePath;

    std::ifstream ifs(filePath, std::ios::binary | std::ios::ate);
    if (!ifs.is_open()) {
        idx.error = "Unable to open XP3 file";
        return idx;
    }
    size_t fileSize = static_cast<size_t>(ifs.tellg());
    if (fileSize < 19) {
        idx.error = "XP3 file too small";
        return idx;
    }

    ifs.seekg(0);
    uint8_t header[32]{};
    ifs.read(reinterpret_cast<char*>(header), std::min<size_t>(32, fileSize));
    if (std::memcmp(header, kXp3Magic, 11) != 0) {
        idx.error = "Invalid XP3 magic header";
        return idx;
    }

    uint64_t indexOffset = ReadLE64(header + 11);
    // KirikiriZ v2 header extension (info size == 0x17 followed by version == 1 and offset at byte 24)
    if (indexOffset == 0x17 && fileSize >= 32) {
        indexOffset = ReadLE64(header + 24);
    }
    if (indexOffset >= fileSize) {
        idx.error = "XP3 index offset out of range";
        return idx;
    }

    ifs.seekg(static_cast<std::streamoff>(indexOffset));
    uint8_t indexFlag = 0;
    ifs.read(reinterpret_cast<char*>(&indexFlag), 1);

    std::vector<uint8_t> tableBytes;
    if ((indexFlag & 0x07) == 1) {
        // Zlib compressed index table
        uint8_t sizes[16]{};
        ifs.read(reinterpret_cast<char*>(sizes), 16);
        uint64_t compSize = ReadLE64(sizes);
        if (compSize == 0 || indexOffset + 17 + compSize > fileSize) {
            idx.error = "Corrupted compressed XP3 index size";
            return idx;
        }
        std::vector<uint8_t> compData(static_cast<size_t>(compSize));
        ifs.read(reinterpret_cast<char*>(compData.data()), static_cast<std::streamsize>(compSize));
        tableBytes = SteamCrypto::DecompressZlibOrGzip(compData.data(), compData.size());
    } else {
        uint8_t sizeBuf[8]{};
        ifs.read(reinterpret_cast<char*>(sizeBuf), 8);
        uint64_t rawSize = ReadLE64(sizeBuf);
        if (rawSize == 0 || indexOffset + 9 + rawSize > fileSize) {
            idx.error = "Corrupted raw XP3 index size";
            return idx;
        }
        tableBytes.resize(static_cast<size_t>(rawSize));
        ifs.read(reinterpret_cast<char*>(tableBytes.data()), static_cast<std::streamsize>(rawSize));
    }

    // Walk 'File' chunks inside index table
    size_t pos = 0;
    while (pos + 12 <= tableBytes.size()) {
        char tag[5]{};
        std::memcpy(tag, tableBytes.data() + pos, 4);
        uint64_t chunkSize = ReadLE64(tableBytes.data() + pos + 4);
        pos += 12;
        if (pos + chunkSize > tableBytes.size()) break;

        if (std::memcmp(tag, "File", 4) == 0) {
            ArchiveEntry entry;
            size_t subPos = pos;
            size_t subEnd = pos + static_cast<size_t>(chunkSize);
            while (subPos + 12 <= subEnd) {
                char subTag[5]{};
                std::memcpy(subTag, tableBytes.data() + subPos, 4);
                uint64_t subSize = ReadLE64(tableBytes.data() + subPos + 4);
                subPos += 12;
                if (subPos + subSize > subEnd) break;
                const uint8_t* p = tableBytes.data() + subPos;

                if (std::memcmp(subTag, "info", 4) == 0 && subSize >= 22) {
                    entry.flags = ReadLE32(p);
                    entry.originalSize = ReadLE64(p + 4);
                    entry.packedSize = ReadLE64(p + 12);
                    uint16_t nameLen = ReadLE16(p + 20);
                    if (22 + static_cast<size_t>(nameLen) * 2 <= subSize) {
                        entry.path = Utf16LeToUtf8(p + 22, nameLen);
                    }
                } else if (std::memcmp(subTag, "segm", 4) == 0 && subSize >= 28) {
                    uint32_t segFlags = ReadLE32(p);
                    entry.compressed = (segFlags & 0x07) != 0;
                    entry.offset = ReadLE64(p + 4);
                    entry.originalSize = ReadLE64(p + 12);
                    entry.packedSize = ReadLE64(p + 20);
                } else if (std::memcmp(subTag, "adlr", 4) == 0 && subSize >= 4) {
                    entry.adler32 = ReadLE32(p);
                }
                subPos += static_cast<size_t>(subSize);
            }
            if (!entry.path.empty()) {
                idx.entries.push_back(std::move(entry));
            }
        }
        pos += static_cast<size_t>(chunkSize);
    }
    return idx;
}

// =========================================================================
// 2. Ren'Py RPA-3.0 / RPA-2.0 Safe Minimal Pickle Index VM
// =========================================================================
struct PickleVal {
    enum Kind { NONE, INT, STR, LIST, TUPLE, DICT, MARK };
    Kind kind = NONE;
    int64_t intVal = 0;
    std::string strVal;
    std::vector<PickleVal> seqVal;
    std::vector<std::pair<std::string, PickleVal>> dictVal;
};

bool ParseRpaPickleIndex(const std::vector<uint8_t>& buf, uint64_t xorKey, std::vector<ArchiveEntry>& outEntries) {
    std::vector<PickleVal> stack;
    std::unordered_map<uint32_t, PickleVal> memo;
    size_t pos = 0;

    auto pop = [&]() -> PickleVal {
        if (stack.empty()) return PickleVal{};
        PickleVal v = std::move(stack.back());
        stack.pop_back();
        return v;
    };

    auto popToMark = [&]() -> std::vector<PickleVal> {
        std::vector<PickleVal> items;
        while (!stack.empty() && stack.back().kind != PickleVal::MARK) {
            items.push_back(std::move(stack.back()));
            stack.pop_back();
        }
        if (!stack.empty() && stack.back().kind == PickleVal::MARK) {
            stack.pop_back();
        }
        std::reverse(items.begin(), items.end());
        return items;
    };

    while (pos < buf.size()) {
        uint8_t op = buf[pos++];
        switch (op) {
            case 0x80: // PROTO
                if (pos < buf.size()) pos++;
                break;
            case 0x95: // FRAME (protocol 4)
                pos += 8;
                break;
            case '(': { // MARK
                PickleVal m; m.kind = PickleVal::MARK;
                stack.push_back(std::move(m));
                break;
            }
            case '}': { // EMPTY_DICT
                PickleVal d; d.kind = PickleVal::DICT;
                stack.push_back(std::move(d));
                break;
            }
            case ']': { // EMPTY_LIST
                PickleVal l; l.kind = PickleVal::LIST;
                stack.push_back(std::move(l));
                break;
            }
            case ')': { // EMPTY_TUPLE
                PickleVal t; t.kind = PickleVal::TUPLE;
                stack.push_back(std::move(t));
                break;
            }
            case 'K': { // BININT1
                if (pos >= buf.size()) return false;
                PickleVal v; v.kind = PickleVal::INT; v.intVal = buf[pos++];
                stack.push_back(std::move(v));
                break;
            }
            case 'M': { // BININT2
                if (pos + 2 > buf.size()) return false;
                PickleVal v; v.kind = PickleVal::INT; v.intVal = ReadLE16(buf.data() + pos);
                pos += 2;
                stack.push_back(std::move(v));
                break;
            }
            case 'J': { // BININT (signed 32-bit LE)
                if (pos + 4 > buf.size()) return false;
                PickleVal v; v.kind = PickleVal::INT;
                v.intVal = static_cast<int32_t>(ReadLE32(buf.data() + pos));
                pos += 4;
                stack.push_back(std::move(v));
                break;
            }
            case 0x8A: { // LONG1
                if (pos >= buf.size()) return false;
                uint8_t n = buf[pos++];
                if (pos + n > buf.size()) return false;
                int64_t val = 0;
                for (uint8_t i = 0; i < n && i < 8; ++i) {
                    val |= static_cast<int64_t>(buf[pos + i]) << (i * 8);
                }
                pos += n;
                PickleVal v; v.kind = PickleVal::INT; v.intVal = val;
                stack.push_back(std::move(v));
                break;
            }
            case 0x8C: // SHORT_BINUNICODE
            case 'C':  // SHORT_BINBYTES
            case 'U': { // SHORT_BINSTRING
                if (pos >= buf.size()) return false;
                uint8_t n = buf[pos++];
                if (pos + n > buf.size()) return false;
                PickleVal v; v.kind = PickleVal::STR;
                v.strVal.assign(reinterpret_cast<const char*>(buf.data() + pos), n);
                pos += n;
                stack.push_back(std::move(v));
                break;
            }
            case 'X': // BINUNICODE
            case 'B': // BINBYTES
            case 'T': { // BINSTRING
                if (pos + 4 > buf.size()) return false;
                uint32_t n = ReadLE32(buf.data() + pos);
                pos += 4;
                if (pos + n > buf.size()) return false;
                PickleVal v; v.kind = PickleVal::STR;
                v.strVal.assign(reinterpret_cast<const char*>(buf.data() + pos), n);
                pos += n;
                stack.push_back(std::move(v));
                break;
            }
            case 0x86: { // TUPLE2
                auto b = pop(); auto a = pop();
                PickleVal t; t.kind = PickleVal::TUPLE;
                t.seqVal.push_back(std::move(a));
                t.seqVal.push_back(std::move(b));
                stack.push_back(std::move(t));
                break;
            }
            case 0x87: { // TUPLE3
                auto c = pop(); auto b = pop(); auto a = pop();
                PickleVal t; t.kind = PickleVal::TUPLE;
                t.seqVal.push_back(std::move(a));
                t.seqVal.push_back(std::move(b));
                t.seqVal.push_back(std::move(c));
                stack.push_back(std::move(t));
                break;
            }
            case 't': { // TUPLE
                PickleVal t; t.kind = PickleVal::TUPLE;
                t.seqVal = popToMark();
                stack.push_back(std::move(t));
                break;
            }
            case 'a': { // APPEND
                auto item = pop();
                if (!stack.empty() && stack.back().kind == PickleVal::LIST) {
                    stack.back().seqVal.push_back(std::move(item));
                }
                break;
            }
            case 'e': { // APPENDS
                auto items = popToMark();
                if (!stack.empty() && stack.back().kind == PickleVal::LIST) {
                    for (auto& it : items) stack.back().seqVal.push_back(std::move(it));
                }
                break;
            }
            case 's': { // SETITEM
                auto val = pop(); auto key = pop();
                if (!stack.empty() && stack.back().kind == PickleVal::DICT) {
                    stack.back().dictVal.emplace_back(key.strVal, std::move(val));
                }
                break;
            }
            case 'u': { // SETITEMS
                auto items = popToMark();
                if (!stack.empty() && stack.back().kind == PickleVal::DICT) {
                    for (size_t i = 0; i + 1 < items.size(); i += 2) {
                        stack.back().dictVal.emplace_back(items[i].strVal, std::move(items[i + 1]));
                    }
                }
                break;
            }
            case 'q': { // BINPUT
                if (pos >= buf.size()) return false;
                uint32_t idx = buf[pos++];
                if (!stack.empty()) memo[idx] = stack.back();
                break;
            }
            case 'r': { // LONG_BINPUT
                if (pos + 4 > buf.size()) return false;
                uint32_t idx = ReadLE32(buf.data() + pos);
                pos += 4;
                if (!stack.empty()) memo[idx] = stack.back();
                break;
            }
            case 0x94: { // MEMOIZE
                uint32_t idx = static_cast<uint32_t>(memo.size());
                if (!stack.empty()) memo[idx] = stack.back();
                break;
            }
            case 'h': { // BINGET
                if (pos >= buf.size()) return false;
                uint32_t idx = buf[pos++];
                stack.push_back(memo[idx]);
                break;
            }
            case 'j': { // LONG_BINGET
                if (pos + 4 > buf.size()) return false;
                uint32_t idx = ReadLE32(buf.data() + pos);
                pos += 4;
                stack.push_back(memo[idx]);
                break;
            }
            case 'c': { // GLOBAL (only allow _codecs.encode used by pickle v2 for bytes)
                size_t nl1 = pos;
                while (nl1 < buf.size() && buf[nl1] != '\n') nl1++;
                if (nl1 >= buf.size()) return false;
                std::string mod(reinterpret_cast<const char*>(buf.data() + pos), nl1 - pos);
                pos = nl1 + 1;
                size_t nl2 = pos;
                while (nl2 < buf.size() && buf[nl2] != '\n') nl2++;
                if (nl2 >= buf.size()) return false;
                std::string cls(reinterpret_cast<const char*>(buf.data() + pos), nl2 - pos);
                pos = nl2 + 1;
                if (mod == "_codecs" && cls == "encode") {
                    PickleVal fn; fn.kind = PickleVal::STR; fn.strVal = "__codecs_encode__";
                    stack.push_back(std::move(fn));
                } else {
                    return false;
                }
                break;
            }
            case 'R': { // REDUCE (apply safe _codecs.encode(str, 'latin1') -> raw prefix bytes)
                auto args = pop();
                auto fn = pop();
                if (fn.strVal == "__codecs_encode__" && args.kind == PickleVal::TUPLE && !args.seqVal.empty()) {
                    PickleVal out; out.kind = PickleVal::STR; out.strVal = args.seqVal[0].strVal;
                    stack.push_back(std::move(out));
                } else {
                    return false;
                }
                break;
            }
            case '.': { // STOP
                if (stack.empty() || stack.back().kind != PickleVal::DICT) {
                    return false;
                }
                const auto& dict = stack.back().dictVal;
                for (const auto& kv : dict) {
                    if (kv.second.kind == PickleVal::LIST && !kv.second.seqVal.empty()) {
                        const auto& tup = kv.second.seqVal[0];
                        if (tup.kind == PickleVal::TUPLE && tup.seqVal.size() >= 2) {
                            ArchiveEntry e;
                            e.path = kv.first;
                            std::replace(e.path.begin(), e.path.end(), '\\', '/');
                            e.offset = static_cast<uint64_t>(tup.seqVal[0].intVal) ^ xorKey;
                            e.originalSize = static_cast<uint64_t>(tup.seqVal[1].intVal) ^ xorKey;
                            e.packedSize = e.originalSize;
                            if (tup.seqVal.size() >= 3 && tup.seqVal[2].kind == PickleVal::STR) {
                                e.prefixBytes = tup.seqVal[2].strVal;
                            }
                            outEntries.push_back(std::move(e));
                        }
                    }
                }
                return true;
            }
            default:
                // Unknown opcode in exotic pickle streams
                return false;
        }
    }
    return false;
}

ArchiveIndex ParseRpa(const std::string& filePath) {
    ArchiveIndex idx;
    idx.format = ArchiveFormat::RENPY_RPA;
    idx.archivePath = filePath;

    std::ifstream ifs(filePath, std::ios::binary | std::ios::ate);
    if (!ifs.is_open()) {
        idx.error = "Unable to open RPA file";
        return idx;
    }
    size_t fileSize = static_cast<size_t>(ifs.tellg());
    ifs.seekg(0);

    std::string headerLine;
    std::getline(ifs, headerLine);
    if (!headerLine.empty() && headerLine.back() == '\r') headerLine.pop_back();

    uint64_t indexOffset = 0;
    uint64_t xorKey = 0;
    std::istringstream iss(headerLine);
    std::string magic, offHex, keyHex;
    iss >> magic >> offHex >> keyHex;
    if (magic == "RPA-3.0") {
        indexOffset = std::stoull(offHex, nullptr, 16);
        xorKey = std::stoull(keyHex, nullptr, 16);
    } else if (magic == "RPA-2.0") {
        indexOffset = std::stoull(offHex, nullptr, 16);
        xorKey = 0;
    } else {
        idx.error = "Unsupported RPA header: " + magic;
        return idx;
    }

    if (indexOffset >= fileSize) {
        idx.error = "RPA index offset exceeds file size";
        return idx;
    }
    size_t compLen = fileSize - static_cast<size_t>(indexOffset);
    std::vector<uint8_t> compBytes(compLen);
    ifs.seekg(static_cast<std::streamoff>(indexOffset));
    ifs.read(reinterpret_cast<char*>(compBytes.data()), static_cast<std::streamsize>(compLen));

    auto pickleBytes = SteamCrypto::DecompressZlibOrGzip(compBytes.data(), compBytes.size());
    if (pickleBytes.empty()) {
        idx.error = "Failed to zlib-decompress RPA index";
        return idx;
    }
    if (!ParseRpaPickleIndex(pickleBytes, xorKey, idx.entries)) {
        idx.error = "Failed to decode RPA pickle index dictionary";
    }
    return idx;
}

// =========================================================================
// 3. ONScripter NSA / SAR Archive Parser + LZSS Decompressor
// =========================================================================
std::vector<uint8_t> DecompressNsaLzss(const uint8_t* src, size_t srcLen, size_t expectedOut) {
    std::vector<uint8_t> out;
    out.reserve(expectedOut);
    uint8_t ring[256]{};
    int ringPos = 239;

    size_t bitOffset = 0;
    auto readBits = [&](int count) -> int {
        int val = 0;
        for (int i = 0; i < count; ++i) {
            size_t byteIdx = bitOffset >> 3;
            if (byteIdx >= srcLen) return -1;
            int bit = (src[byteIdx] >> (7 - (bitOffset & 7))) & 1;
            val = (val << 1) | bit;
            bitOffset++;
        }
        return val;
    };

    while (out.size() < expectedOut) {
        int flag = readBits(1);
        if (flag < 0) break;
        if (flag == 1) {
            int ch = readBits(8);
            if (ch < 0) break;
            uint8_t b = static_cast<uint8_t>(ch);
            out.push_back(b);
            ring[ringPos] = b;
            ringPos = (ringPos + 1) & 0xFF;
        } else {
            int pos = readBits(8);
            int len = readBits(4);
            if (pos < 0 || len < 0) break;
            len += 2;
            for (int i = 0; i < len && out.size() < expectedOut; ++i) {
                uint8_t b = ring[(pos + i) & 0xFF];
                out.push_back(b);
                ring[ringPos] = b;
                ringPos = (ringPos + 1) & 0xFF;
            }
        }
    }
    return out;
}

ArchiveIndex ParseNsa(const std::string& filePath) {
    ArchiveIndex idx;
    idx.format = ArchiveFormat::ONSCRIPTER_NSA;
    idx.archivePath = filePath;

    std::ifstream ifs(filePath, std::ios::binary | std::ios::ate);
    if (!ifs.is_open()) {
        idx.error = "Unable to open NSA archive";
        return idx;
    }
    size_t fileSize = static_cast<size_t>(ifs.tellg());
    if (fileSize < 6) {
        idx.error = "NSA file too small";
        return idx;
    }
    ifs.seekg(0);
    uint8_t hdr[6]{};
    ifs.read(reinterpret_cast<char*>(hdr), 6);
    uint16_t count = ReadBE16(hdr);
    uint32_t dataBaseOffset = ReadBE32(hdr + 2);
    if (dataBaseOffset > fileSize) {
        idx.error = "Invalid NSA data base offset";
        return idx;
    }

    std::vector<uint8_t> toc(dataBaseOffset - 6);
    ifs.read(reinterpret_cast<char*>(toc.data()), static_cast<std::streamsize>(toc.size()));

    size_t pos = 0;
    for (uint16_t i = 0; i < count && pos < toc.size(); ++i) {
        size_t nameStart = pos;
        while (pos < toc.size() && toc[pos] != 0) pos++;
        if (pos >= toc.size()) break;
        std::string name(reinterpret_cast<const char*>(toc.data() + nameStart), pos - nameStart);
        std::replace(name.begin(), name.end(), '\\', '/');
        pos++; // skip NUL

        if (pos + 13 > toc.size()) break;
        uint8_t compType = toc[pos];
        uint32_t relOffset = ReadBE32(toc.data() + pos + 1);
        uint32_t compLen = ReadBE32(toc.data() + pos + 5);
        uint32_t origLen = ReadBE32(toc.data() + pos + 9);
        pos += 13;

        ArchiveEntry e;
        e.path = std::move(name);
        e.flags = compType;
        e.compressed = (compType != 0);
        e.offset = static_cast<uint64_t>(dataBaseOffset) + relOffset;
        e.packedSize = compLen;
        e.originalSize = origLen;
        idx.entries.push_back(std::move(e));
    }
    return idx;
}

} // namespace

ArchiveFormat ArchiveReader::DetectFormat(const std::string& filePath) {
    std::ifstream ifs(filePath, std::ios::binary);
    if (!ifs.is_open()) return ArchiveFormat::UNKNOWN;
    uint8_t magic[12]{};
    ifs.read(reinterpret_cast<char*>(magic), sizeof(magic));
    if (std::memcmp(magic, kXp3Magic, 11) == 0) {
        return ArchiveFormat::KIRIKIRI_XP3;
    }
    if (std::memcmp(magic, "RPA-3.0 ", 8) == 0 || std::memcmp(magic, "RPA-2.0 ", 8) == 0) {
        return ArchiveFormat::RENPY_RPA;
    }
    std::string lower = filePath;
    std::transform(lower.begin(), lower.end(), lower.begin(), ::tolower);
    if (lower.size() >= 4 && (lower.substr(lower.size() - 4) == ".nsa" || lower.substr(lower.size() - 4) == ".sar")) {
        return ArchiveFormat::ONSCRIPTER_NSA;
    }
    return ArchiveFormat::UNKNOWN;
}

ArchiveIndex ArchiveReader::ReadIndex(const std::string& filePath) {
    ArchiveFormat fmt = DetectFormat(filePath);
    if (fmt == ArchiveFormat::KIRIKIRI_XP3) return ParseXp3(filePath);
    if (fmt == ArchiveFormat::RENPY_RPA) return ParseRpa(filePath);
    if (fmt == ArchiveFormat::ONSCRIPTER_NSA) return ParseNsa(filePath);

    ArchiveIndex empty;
    empty.archivePath = filePath;
    empty.error = "Unrecognized archive format";
    return empty;
}

std::vector<uint8_t> ArchiveReader::ExtractEntry(const std::string& filePath, const std::string& entryPath) {
    ArchiveIndex idx = ReadIndex(filePath);
    std::string target = entryPath;
    std::replace(target.begin(), target.end(), '\\', '/');
    std::string targetLower = target;
    std::transform(targetLower.begin(), targetLower.end(), targetLower.begin(), ::tolower);

    const ArchiveEntry* matched = nullptr;
    for (const auto& e : idx.entries) {
        if (e.path == target) {
            matched = &e;
            break;
        }
    }
    if (matched == nullptr) {
        for (const auto& e : idx.entries) {
            std::string ep = e.path;
            std::transform(ep.begin(), ep.end(), ep.begin(), ::tolower);
            if (ep == targetLower) {
                matched = &e;
                break;
            }
        }
    }
    if (matched == nullptr) return {};

    std::ifstream ifs(filePath, std::ios::binary);
    if (!ifs.is_open()) return {};
    ifs.seekg(static_cast<std::streamoff>(matched->offset));

    size_t readLen = static_cast<size_t>(matched->compressed ? matched->packedSize : matched->originalSize);
    if (idx.format == ArchiveFormat::RENPY_RPA && matched->prefixBytes.size() <= readLen) {
        readLen -= matched->prefixBytes.size();
    }
    std::vector<uint8_t> raw(readLen);
    if (readLen > 0) {
        ifs.read(reinterpret_cast<char*>(raw.data()), static_cast<std::streamsize>(readLen));
    }

    if (idx.format == ArchiveFormat::KIRIKIRI_XP3) {
        if (matched->compressed) {
            return SteamCrypto::DecompressZlibOrGzip(raw.data(), raw.size());
        }
        return raw;
    }
    if (idx.format == ArchiveFormat::RENPY_RPA) {
        if (!matched->prefixBytes.empty()) {
            std::vector<uint8_t> full;
            full.reserve(matched->prefixBytes.size() + raw.size());
            full.insert(full.end(), matched->prefixBytes.begin(), matched->prefixBytes.end());
            full.insert(full.end(), raw.begin(), raw.end());
            return full;
        }
        return raw;
    }
    if (idx.format == ArchiveFormat::ONSCRIPTER_NSA) {
        if (matched->flags == 2) {
            return DecompressNsaLzss(raw.data(), raw.size(), static_cast<size_t>(matched->originalSize));
        }
        return raw;
    }
    return raw;
}

int ArchiveReader::ExtractAll(const std::string& filePath, const std::string& outputDir) {
    ArchiveIndex idx = ReadIndex(filePath);
    if (!idx.error.empty()) return -1;
    int extracted = 0;
    for (const auto& e : idx.entries) {
        auto data = ExtractEntry(filePath, e.path);
        std::filesystem::path dest = std::filesystem::path(outputDir) / e.path;
        std::filesystem::create_directories(dest.parent_path());
        std::ofstream ofs(dest, std::ios::binary);
        if (ofs.is_open()) {
            ofs.write(reinterpret_cast<const char*>(data.data()), static_cast<std::streamsize>(data.size()));
            extracted++;
        }
    }
    return extracted;
}

std::string ArchiveReader::IndexToJson(const ArchiveIndex& idx) {
    const char* fmtName = "unknown";
    if (idx.format == ArchiveFormat::KIRIKIRI_XP3) fmtName = "kirikiri_xp3";
    else if (idx.format == ArchiveFormat::RENPY_RPA) fmtName = "renpy_rpa";
    else if (idx.format == ArchiveFormat::ONSCRIPTER_NSA) fmtName = "onscripter_nsa";

    std::ostringstream oss;
    oss << "{\"format\":\"" << fmtName
        << "\",\"entryCount\":" << idx.entries.size()
        << ",\"error\":\"" << EscapeJson(idx.error) << "\",\"entries\":[";
    size_t cap = std::min<size_t>(idx.entries.size(), 500);
    for (size_t i = 0; i < cap; ++i) {
        if (i > 0) oss << ",";
        const auto& e = idx.entries[i];
        oss << "{\"path\":\"" << EscapeJson(e.path)
            << "\",\"size\":" << e.originalSize
            << ",\"packed\":" << e.packedSize
            << ",\"compressed\":" << (e.compressed ? "true" : "false") << "}";
    }
    oss << "]}";
    return oss.str();
}

// Kirikiri TLG5.0 (+ TLG0.0 SDS wrapper) decoder -> 32-bit BGRA BMP bytes for native ArkUI Image display
std::vector<uint8_t> ArchiveReader::DecodeTlgToBmp(const uint8_t* data, size_t len) {
    if (data == nullptr || len < 26) {
        return {};
    }
    const uint8_t* p = data;
    size_t remain = len;

    // Unwrap TLG0.0 SDS header if present
    if (remain >= 15 && std::memcmp(p, "TLG0.0\x00sds\x1a", 11) == 0) {
        uint32_t rawLen = ReadLE32(p + 11);
        p += 15;
        remain -= 15;
        if (rawLen > 0 && rawLen < remain) {
            remain = rawLen;
        }
    }

    // Verify TLG5.0\0raw\x1a signature
    if (remain < 24 || std::memcmp(p, "TLG5.0\x00raw\x1a", 11) != 0) {
        return {};
    }
    uint8_t colors = p[11];
    if (colors != 3 && colors != 4) {
        return {};
    }
    uint32_t width = ReadLE32(p + 12);
    uint32_t height = ReadLE32(p + 16);
    uint32_t blockHeight = ReadLE32(p + 20);
    if (width == 0 || height == 0 || blockHeight == 0 || width > 8192 || height > 8192) {
        return {};
    }
    uint32_t blockCount = (height + blockHeight - 1) / blockHeight;
    size_t pos = 24 + static_cast<size_t>(blockCount) * 4;
    if (pos > remain) {
        return {};
    }

    // Allocate 32-bit BGRA pixels (top-down in memory, written top-down with negative height BMP)
    std::vector<uint8_t> bgra(static_cast<size_t>(width) * height * 4, 255);
    std::vector<uint8_t> text(4096, 0);
    uint32_t r = 0;

    auto lzssDecompress = [&](const uint8_t* src, size_t srcLen, uint8_t* dst, size_t dstCap) {
        size_t sp = 0, dp = 0;
        uint32_t flags = 0;
        while (sp < srcLen && dp < dstCap) {
            if (((flags >>= 1) & 256) == 0) {
                flags = src[sp++] | 0xFF00u;
                if (sp >= srcLen) break;
            }
            if (flags & 1) {
                if (sp + 2 > srcLen) break;
                uint32_t b0 = src[sp++];
                uint32_t b1 = src[sp++];
                uint32_t mpos = b0 | ((b1 & 0x0Fu) << 8);
                uint32_t mlen = ((b1 & 0xF0u) >> 4) + 3;
                if (mlen == 18 && sp < srcLen) {
                    mlen += src[sp++];
                }
                for (uint32_t k = 0; k < mlen && dp < dstCap; ++k) {
                    uint8_t c = text[mpos];
                    mpos = (mpos + 1) & 4095;
                    dst[dp++] = c;
                    text[r] = c;
                    r = (r + 1) & 4095;
                }
            } else {
                uint8_t c = src[sp++];
                dst[dp++] = c;
                text[r] = c;
                r = (r + 1) & 4095;
            }
        }
    };

    std::vector<std::vector<uint8_t>> planeBuf(colors, std::vector<uint8_t>(static_cast<size_t>(width) * blockHeight, 0));
    std::vector<uint8_t> prevLine(static_cast<size_t>(width) * 4, 0);

    for (uint32_t yBlk = 0; yBlk < height; yBlk += blockHeight) {
        uint32_t curH = std::min<uint32_t>(blockHeight, height - yBlk);
        for (uint8_t c = 0; c < colors; ++c) {
            if (pos + 5 > remain) return {};
            uint8_t mark = p[pos++];
            uint32_t blkSize = ReadLE32(p + pos);
            pos += 4;
            if (pos + blkSize > remain) return {};
            size_t need = static_cast<size_t>(width) * curH;
            if (mark == 0) {
                lzssDecompress(p + pos, blkSize, planeBuf[c].data(), need);
            } else {
                std::memcpy(planeBuf[c].data(), p + pos, std::min<size_t>(blkSize, need));
            }
            pos += blkSize;
        }
        for (uint32_t y = 0; y < curH; ++y) {
            uint8_t* dstRow = bgra.data() + static_cast<size_t>(yBlk + y) * width * 4;
            uint8_t pr = 0, pg = 0, pb = 0, pa = 0;
            for (uint32_t x = 0; x < width; ++x) {
                size_t idxPx = static_cast<size_t>(y) * width + x;
                uint8_t b = planeBuf[0][idxPx];
                uint8_t g = planeBuf[1][idxPx];
                uint8_t rv = planeBuf[2][idxPx];
                uint8_t a = (colors == 4) ? planeBuf[3][idxPx] : 0;
                b = static_cast<uint8_t>(b + g);
                rv = static_cast<uint8_t>(rv + g);
                pb = static_cast<uint8_t>(pb + b);
                pg = static_cast<uint8_t>(pg + g);
                pr = static_cast<uint8_t>(pr + rv);
                pa = static_cast<uint8_t>(pa + a);

                uint8_t fb = static_cast<uint8_t>(prevLine[x * 4 + 0] + pb);
                uint8_t fg = static_cast<uint8_t>(prevLine[x * 4 + 1] + pg);
                uint8_t fr = static_cast<uint8_t>(prevLine[x * 4 + 2] + pr);
                uint8_t fa = (colors == 4) ? static_cast<uint8_t>(prevLine[x * 4 + 3] + pa) : 255;

                prevLine[x * 4 + 0] = fb;
                prevLine[x * 4 + 1] = fg;
                prevLine[x * 4 + 2] = fr;
                prevLine[x * 4 + 3] = fa;

                dstRow[x * 4 + 0] = fb;
                dstRow[x * 4 + 1] = fg;
                dstRow[x * 4 + 2] = fr;
                dstRow[x * 4 + 3] = fa;
            }
        }
    }

    // Wrap into standard 54-byte top-down 32-bit BGRA BMP
    uint32_t pixelBytes = static_cast<uint32_t>(bgra.size());
    uint32_t fileBytes = 54 + pixelBytes;
    std::vector<uint8_t> bmp(fileBytes, 0);
    bmp[0] = 'B'; bmp[1] = 'M';
    auto put32 = [&](size_t off, uint32_t v) {
        bmp[off] = v & 0xFF; bmp[off+1] = (v >> 8) & 0xFF;
        bmp[off+2] = (v >> 16) & 0xFF; bmp[off+3] = (v >> 24) & 0xFF;
    };
    put32(2, fileBytes);
    put32(10, 54);
    put32(14, 40);
    put32(18, width);
    put32(22, static_cast<uint32_t>(-static_cast<int32_t>(height))); // top-down
    bmp[26] = 1; // planes
    bmp[28] = 32; // bpp
    put32(34, pixelBytes);
    std::memcpy(bmp.data() + 54, bgra.data(), pixelBytes);
    return bmp;
}

} // namespace harmonygal
