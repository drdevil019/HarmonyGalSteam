#include "archive_formats.h"
#include "steam_crypto.h"

#include <algorithm>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <list>
#include <memory>
#include <mutex>
#include <sstream>
#include <sys/stat.h>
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
                    size_t segOff = 0;
                    uint64_t totalOrig = 0;
                    uint64_t totalPacked = 0;
                    while (segOff + 28 <= subSize) {
                        const uint8_t* sp = p + segOff;
                        Xp3Segment seg;
                        uint32_t segFlags = ReadLE32(sp);
                        seg.compressed = (segFlags & 0x07) != 0;
                        seg.offset = ReadLE64(sp + 4);
                        seg.originalSize = ReadLE64(sp + 12);
                        seg.packedSize = ReadLE64(sp + 20);
                        totalOrig += seg.originalSize;
                        totalPacked += seg.packedSize;
                        entry.segments.push_back(seg);
                        segOff += 28;
                    }
                    if (!entry.segments.empty()) {
                        entry.compressed = entry.segments[0].compressed;
                        entry.offset = entry.segments[0].offset;
                        entry.originalSize = totalOrig;
                        entry.packedSize = totalPacked;
                    }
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
    uint8_t magic[16]{};
    ifs.read(reinterpret_cast<char*>(magic), sizeof(magic));
    if (std::memcmp(magic, kXp3Magic, 11) == 0) {
        return ArchiveFormat::KIRIKIRI_XP3;
    }
    if (std::memcmp(magic, "RPA-3.0 ", 8) == 0 || std::memcmp(magic, "RPA-2.0 ", 8) == 0) {
        return ArchiveFormat::RENPY_RPA;
    }
    if (std::memcmp(magic, "pf8", 3) == 0 || std::memcmp(magic, "pf6", 3) == 0) {
        return ArchiveFormat::ARTEMIS_PFS;
    }
    if (std::memcmp(magic, "PackFile    ", 12) == 0 || std::memcmp(magic, "BURIKO ARC20", 12) == 0) {
        return ArchiveFormat::BGI_ARC;
    }
    std::string lower = filePath;
    std::transform(lower.begin(), lower.end(), lower.begin(), ::tolower);
    if (lower.size() >= 4 && (lower.substr(lower.size() - 4) == ".nsa" || lower.substr(lower.size() - 4) == ".sar")) {
        return ArchiveFormat::ONSCRIPTER_NSA;
    }
    return ArchiveFormat::UNKNOWN;
}

namespace {

ArchiveIndex ParseArtemisPfs(const std::string& filePath) {
    ArchiveIndex idx;
    idx.format = ArchiveFormat::ARTEMIS_PFS;
    idx.archivePath = filePath;
    std::ifstream ifs(filePath, std::ios::binary | std::ios::ate);
    if (!ifs.is_open()) { idx.error = "Unable to open PFS archive"; return idx; }
    size_t fileSize = static_cast<size_t>(ifs.tellg());
    if (fileSize < 12) { idx.error = "PFS file too small"; return idx; }
    ifs.seekg(0);
    uint8_t hdr[11]{};
    ifs.read(reinterpret_cast<char*>(hdr), 11);
    bool isPf8 = (std::memcmp(hdr, "pf8", 3) == 0);
    uint32_t indexSize = ReadLE32(hdr + 3);
    uint32_t count = ReadLE32(hdr + 7);
    if (indexSize < 4 || 7 + static_cast<size_t>(indexSize) > fileSize || count > 200000) {
        idx.error = "Invalid PFS index header";
        return idx;
    }
    std::vector<uint8_t> table(indexSize);
    ifs.seekg(7);
    ifs.read(reinterpret_cast<char*>(table.data()), static_cast<std::streamsize>(indexSize));

    // For pf8, compute 20-byte SHA-1 XOR key over raw index table bytes
    std::string xorKeyBytes;
    if (isPf8) {
        std::string hex = SteamCrypto::Sha1Hex(table.data(), table.size());
        if (hex.size() == 40) {
            xorKeyBytes.resize(20);
            for (size_t i = 0; i < 20; ++i) {
                auto hVal = [](char c) -> uint8_t {
                    if (c >= '0' && c <= '9') return static_cast<uint8_t>(c - '0');
                    if (c >= 'a' && c <= 'f') return static_cast<uint8_t>(c - 'a' + 10);
                    if (c >= 'A' && c <= 'F') return static_cast<uint8_t>(c - 'A' + 10);
                    return 0;
                };
                xorKeyBytes[i] = static_cast<char>((hVal(hex[i * 2]) << 4) | hVal(hex[i * 2 + 1]));
            }
        }
    }

    size_t pos = 4; // skip count
    for (uint32_t i = 0; i < count && pos + 4 <= table.size(); ++i) {
        uint32_t nameLen = ReadLE32(table.data() + pos);
        pos += 4;
        if (pos + nameLen + 12 > table.size()) break;
        std::string name(reinterpret_cast<const char*>(table.data() + pos), nameLen);
        std::replace(name.begin(), name.end(), '\\', '/');
        pos += nameLen;
        pos += 4; // reserved
        uint32_t offset = ReadLE32(table.data() + pos);
        uint32_t size = ReadLE32(table.data() + pos + 4);
        pos += 8;

        ArchiveEntry e;
        e.path = std::move(name);
        e.offset = offset;
        e.originalSize = size;
        e.packedSize = size;
        e.compressed = false;
        e.flags = isPf8 ? 8 : 6;
        e.prefixBytes = xorKeyBytes; // store 20-byte XOR key for pf8 extraction
        idx.entries.push_back(std::move(e));
    }
    return idx;
}

ArchiveIndex ParseBgiArc(const std::string& filePath) {
    ArchiveIndex idx;
    idx.format = ArchiveFormat::BGI_ARC;
    idx.archivePath = filePath;
    std::ifstream ifs(filePath, std::ios::binary | std::ios::ate);
    if (!ifs.is_open()) { idx.error = "Unable to open BGI ARC archive"; return idx; }
    size_t fileSize = static_cast<size_t>(ifs.tellg());
    if (fileSize < 16) { idx.error = "BGI ARC file too small"; return idx; }
    ifs.seekg(0);
    uint8_t hdr[16]{};
    ifs.read(reinterpret_cast<char*>(hdr), 16);
    bool isV2 = (std::memcmp(hdr, "BURIKO ARC20", 12) == 0);
    uint32_t count = ReadLE32(hdr + 12);
    size_t recSize = isV2 ? 128 : 32;
    size_t nameMax = isV2 ? 96 : 16;
    uint64_t dataBase = 16 + static_cast<uint64_t>(count) * recSize;
    if (count > 100000 || dataBase > fileSize) {
        idx.error = "Invalid BGI ARC entry table";
        return idx;
    }
    std::vector<uint8_t> toc(static_cast<size_t>(count) * recSize);
    ifs.read(reinterpret_cast<char*>(toc.data()), static_cast<std::streamsize>(toc.size()));
    for (uint32_t i = 0; i < count; ++i) {
        const uint8_t* rec = toc.data() + static_cast<size_t>(i) * recSize;
        size_t nLen = 0;
        while (nLen < nameMax && rec[nLen] != 0) nLen++;
        std::string name(reinterpret_cast<const char*>(rec), nLen);
        std::replace(name.begin(), name.end(), '\\', '/');
        uint32_t relOff = ReadLE32(rec + nameMax);
        uint32_t sz = ReadLE32(rec + nameMax + 4);
        if (!name.empty()) {
            ArchiveEntry e;
            e.path = std::move(name);
            e.offset = dataBase + relOff;
            e.originalSize = sz;
            e.packedSize = sz;
            e.compressed = false;
            idx.entries.push_back(std::move(e));
        }
    }
    return idx;
}

} // namespace

namespace {

constexpr size_t kMaxArchiveCacheEntries = 12;
constexpr uint64_t kMaxSingleExtractBytes = 32ULL * 1024ULL * 1024ULL; // 32 MB OOM safety cap

struct CachedArchiveItem {
    std::string cacheKey;
    std::shared_ptr<ArchiveIndex> index;
};

std::mutex g_archiveCacheMutex;
std::list<CachedArchiveItem> g_archiveCache;

std::string MakeArchiveCacheKey(const std::string& filePath) {
    struct stat st{};
    if (stat(filePath.c_str(), &st) == 0) {
        return filePath + "|" + std::to_string(static_cast<int64_t>(st.st_size)) + "|" +
               std::to_string(static_cast<int64_t>(st.st_mtime));
    }
    return filePath;
}

std::shared_ptr<ArchiveIndex> GetCachedOrReadIndex(const std::string& filePath) {
    std::string key = MakeArchiveCacheKey(filePath);
    {
        std::lock_guard<std::mutex> lock(g_archiveCacheMutex);
        for (auto it = g_archiveCache.begin(); it != g_archiveCache.end(); ++it) {
            if (it->cacheKey == key) {
                auto found = it->index;
                g_archiveCache.splice(g_archiveCache.begin(), g_archiveCache, it);
                return found;
            }
        }
    }
    auto parsed = std::make_shared<ArchiveIndex>(ArchiveReader::ReadIndex(filePath));
    if (parsed->error.empty() && !parsed->entries.empty()) {
        std::lock_guard<std::mutex> lock(g_archiveCacheMutex);
        g_archiveCache.push_front(CachedArchiveItem{ key, parsed });
        while (g_archiveCache.size() > kMaxArchiveCacheEntries) {
            g_archiveCache.pop_back();
        }
    }
    return parsed;
}

} // namespace

void ArchiveReader::ClearCache() {
    std::lock_guard<std::mutex> lock(g_archiveCacheMutex);
    g_archiveCache.clear();
}

ArchiveIndex ArchiveReader::ReadIndex(const std::string& filePath) {
    ArchiveFormat fmt = DetectFormat(filePath);
    if (fmt == ArchiveFormat::KIRIKIRI_XP3) return ParseXp3(filePath);
    if (fmt == ArchiveFormat::RENPY_RPA) return ParseRpa(filePath);
    if (fmt == ArchiveFormat::ONSCRIPTER_NSA) return ParseNsa(filePath);
    if (fmt == ArchiveFormat::ARTEMIS_PFS) return ParseArtemisPfs(filePath);
    if (fmt == ArchiveFormat::BGI_ARC) return ParseBgiArc(filePath);

    ArchiveIndex empty;
    empty.archivePath = filePath;
    empty.error = "Unrecognized archive format";
    return empty;
}

std::vector<uint8_t> ArchiveReader::ExtractEntry(const std::string& filePath, const std::string& entryPath) {
    auto idxPtr = GetCachedOrReadIndex(filePath);
    const ArchiveIndex& idx = *idxPtr;
    if (!idx.error.empty() || idx.entries.empty()) return {};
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
    if (matched->originalSize > kMaxSingleExtractBytes || matched->packedSize > kMaxSingleExtractBytes) {
        return {};
    }

    std::ifstream ifs(filePath, std::ios::binary);
    if (!ifs.is_open()) return {};

    if (idx.format == ArchiveFormat::KIRIKIRI_XP3 && !matched->segments.empty()) {
        std::vector<uint8_t> combined;
        combined.reserve(static_cast<size_t>(matched->originalSize));
        for (const auto& seg : matched->segments) {
            size_t segReadLen = static_cast<size_t>(seg.compressed ? seg.packedSize : seg.originalSize);
            if (segReadLen == 0) continue;
            std::vector<uint8_t> segRaw(segReadLen);
            ifs.seekg(static_cast<std::streamoff>(seg.offset));
            ifs.read(reinterpret_cast<char*>(segRaw.data()), static_cast<std::streamsize>(segReadLen));
            if (seg.compressed) {
                auto dec = SteamCrypto::DecompressZlibOrGzip(segRaw.data(), segRaw.size());
                combined.insert(combined.end(), dec.begin(), dec.end());
            } else {
                combined.insert(combined.end(), segRaw.begin(), segRaw.end());
            }
        }
        return combined;
    }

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
    if (idx.format == ArchiveFormat::ARTEMIS_PFS && matched->flags == 8 && matched->prefixBytes.size() == 20) {
        for (size_t i = 0; i < raw.size(); ++i) {
            raw[i] ^= static_cast<uint8_t>(matched->prefixBytes[i % 20]);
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
    else if (idx.format == ArchiveFormat::ARTEMIS_PFS) fmtName = "artemis_pfs";
    else if (idx.format == ArchiveFormat::BGI_ARC) fmtName = "bgi_arc";

    std::ostringstream oss;
    oss << "{\"format\":\"" << fmtName
        << "\",\"entryCount\":" << idx.entries.size()
        << ",\"error\":\"" << EscapeJson(idx.error) << "\",\"entries\":[";
    size_t cap = std::min<size_t>(idx.entries.size(), 25000);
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

// Helper: Wrap 32-bit top-down BGRA pixels into a standard 54-byte BMP buffer
namespace {

std::vector<uint8_t> EncodeBgraToBmp(const std::vector<uint8_t>& bgra, uint32_t width, uint32_t height) {
    uint32_t pixelBytes = static_cast<uint32_t>(bgra.size());
    uint32_t fileBytes = 54 + pixelBytes;
    std::vector<uint8_t> bmp(fileBytes, 0);
    bmp[0] = 'B'; bmp[1] = 'M';
    auto put32 = [&](size_t off, uint32_t v) {
        bmp[off] = v & 0xFF; bmp[off + 1] = (v >> 8) & 0xFF;
        bmp[off + 2] = (v >> 16) & 0xFF; bmp[off + 3] = (v >> 24) & 0xFF;
    };
    put32(2, fileBytes);
    put32(10, 54);
    put32(14, 40);
    put32(18, width);
    put32(22, static_cast<uint32_t>(-static_cast<int32_t>(height))); // top-down
    bmp[26] = 1;
    bmp[28] = 32;
    put32(34, pixelBytes);
    std::memcpy(bmp.data() + 54, bgra.data(), pixelBytes);
    return bmp;
}

// Kirikiri TLG6.0 Decoder (used by KirikiriZ / Yuzusoft / modern Steam VNs)
std::vector<uint8_t> DecodeTlg6ToBmp(const uint8_t* p, size_t remain) {
    if (remain < 36 || std::memcmp(p, "TLG6.0\x00raw\x1a", 11) != 0) {
        return {};
    }
    uint8_t colors = p[11];
    uint8_t dataFlag = p[12];
    uint8_t colorType = p[13];
    uint8_t externalGolomb = p[14];
    if ((colors != 1 && colors != 3 && colors != 4) || dataFlag != 0 || colorType != 0 || externalGolomb != 0) {
        return {};
    }
    uint32_t width = ReadLE32(p + 15);
    uint32_t height = ReadLE32(p + 19);
    uint32_t maxBitLength = ReadLE32(p + 23);
    (void)maxBitLength;
    if (width == 0 || height == 0 || width > 4096 || height > 4096) {
        return {};
    }

    constexpr uint32_t kWBlockSize = 8;
    constexpr uint32_t kHBlockSize = 8;
    constexpr uint32_t kGolombNCount = 4;
    static const int kGolombCompressed[kGolombNCount][9] = {
        { 3, 7, 15, 27, 63, 108, 223, 448, 130 },
        { 3, 5, 13, 24, 51,  95, 192, 384, 257 },
        { 2, 5, 12, 21, 39,  86, 155, 320, 384 },
        { 2, 3,  9, 18, 33,  61, 129, 258, 511 }
    };
    uint8_t golombBitLen[kGolombNCount * 2 * 128][kGolombNCount]{};
    for (int n = 0; n < static_cast<int>(kGolombNCount); ++n) {
        int a = 0;
        for (int i = 0; i < 9; ++i) {
            for (int j = 0; j < kGolombCompressed[n][i]; ++j) {
                if (a < static_cast<int>(kGolombNCount * 2 * 128)) {
                    golombBitLen[a++][n] = static_cast<uint8_t>(i);
                }
            }
        }
    }

    uint32_t xBlockCount = (width - 1) / kWBlockSize + 1;
    uint32_t yBlockCount = (height - 1) / kHBlockSize + 1;
    uint32_t mainCount = width / kWBlockSize;
    uint32_t fraction = width - mainCount * kWBlockSize;

    size_t pos = 27;
    if (pos + 4 > remain) return {};
    uint32_t filterBitLen = ReadLE32(p + pos);
    pos += 4;
    uint32_t filterByteLen = (filterBitLen + 7) / 8;
    if (pos + filterByteLen > remain) return {};

    // LZSS decompress filter types (1 byte per 8x8 block)
    std::vector<uint8_t> filterTypes(static_cast<size_t>(xBlockCount) * yBlockCount, 0);
    {
        uint8_t text[4096];
        for (int i = 0; i < 32; ++i) {
            for (int j = 0; j < 16; ++j) {
                for (int k = 0; k < 4; ++k) {
                    int idx = i * 16 * 4 + j * 4 + k;
                    if (idx < 4096) text[idx] = static_cast<uint8_t>(i);
                }
            }
        }
        for (int i = 2048; i < 4096; ++i) text[i] = 0;
        uint32_t r = 0;
        size_t sp = 0, dp = 0;
        uint32_t flags = 0;
        const uint8_t* src = p + pos;
        while (sp < filterByteLen && dp < filterTypes.size()) {
            if (((flags >>= 1) & 256) == 0) {
                flags = src[sp++] | 0xFF00u;
                if (sp >= filterByteLen) break;
            }
            if (flags & 1) {
                if (sp + 2 > filterByteLen) break;
                uint32_t b0 = src[sp++];
                uint32_t b1 = src[sp++];
                uint32_t mpos = b0 | ((b1 & 0x0Fu) << 8);
                uint32_t mlen = ((b1 & 0xF0u) >> 4) + 3;
                if (mlen == 18 && sp < filterByteLen) mlen += src[sp++];
                for (uint32_t k = 0; k < mlen && dp < filterTypes.size(); ++k) {
                    uint8_t c = text[mpos];
                    mpos = (mpos + 1) & 4095;
                    filterTypes[dp++] = c;
                    text[r] = c;
                    r = (r + 1) & 4095;
                }
            } else {
                uint8_t c = src[sp++];
                filterTypes[dp++] = c;
                text[r] = c;
                r = (r + 1) & 4095;
            }
        }
    }
    pos += filterByteLen;

    auto decodeGolombLine = [&](uint8_t* pixelBuf, size_t pixelCount, const uint8_t* bitPool, size_t bitPoolBytes) {
        int n = static_cast<int>(kGolombNCount) - 1;
        int a = 0;
        size_t bitPos = 0;
        auto getBit = [&]() -> int {
            size_t bi = bitPos >> 3;
            if (bi >= bitPoolBytes) return 0;
            int b = (bitPool[bi] >> (bitPos & 7)) & 1;
            bitPos++;
            return b;
        };
        auto getBits = [&](int count) -> uint32_t {
            uint32_t v = 0;
            for (int i = 0; i < count; ++i) {
                v |= static_cast<uint32_t>(getBit()) << i;
            }
            return v;
        };
        auto getZeroCount = [&]() -> int {
            int cnt = 0;
            while (bitPos < bitPoolBytes * 8) {
                if (getBit() != 0) break;
                cnt++;
                if (cnt > 256) break;
            }
            return cnt;
        };

        int zero = (getBit() == 0) ? 1 : 0;
        size_t pIdx = 0;
        while (pIdx < pixelCount && (bitPos >> 3) < bitPoolBytes) {
            int count = 0;
            int z = getZeroCount();
            if (z >= 0) {
                count = static_cast<int>((1u << z) + getBits(z));
            }
            if (zero) {
                for (int i = 0; i < count && pIdx < pixelCount; ++i) {
                    pixelBuf[pIdx * 4] = 0;
                    pIdx++;
                }
            } else {
                for (int i = 0; i < count && pIdx < pixelCount; ++i) {
                    int b = getZeroCount();
                    int k = golombBitLen[std::min(a, static_cast<int>(kGolombNCount * 2 * 128 - 1))][n];
                    int v = static_cast<int>((b << k) + getBits(k));
                    int sign = (v & 1) - 1;
                    v >>= 1;
                    a += v;
                    int8_t val = static_cast<int8_t>(((v ^ sign) + sign + 1));
                    pixelBuf[pIdx * 4] = static_cast<uint8_t>(val);
                    pIdx++;
                    if (--n < 0) {
                        a >>= 1;
                        n = static_cast<int>(kGolombNCount) - 1;
                    }
                }
            }
            zero ^= 1;
        }
    };

    auto applyColorFilter = [](uint32_t px, int code) -> uint32_t {
        uint8_t b = px & 0xFF;
        uint8_t g = (px >> 8) & 0xFF;
        uint8_t r = (px >> 16) & 0xFF;
        uint8_t a = (px >> 24) & 0xFF;
        switch (code & 0x0F) {
            case 0: break;
            case 1: b += g; r += g; break;
            case 2: g += b; r += g; break;
            case 3: g += r; b += g; break;
            case 4: b += r; g += b; r += g; break;
            case 5: b += r; g += b; break;
            case 6: b += g; break;
            case 7: g += b; break;
            case 8: r += g; break;
            case 9: r += b; g += r; b += g; break;
            case 10: r += b; g += r; break;
            case 11: g += r; b += r; break;
            case 12: g += r; b += g; r += b; break;
            case 13: b += g; r += b; g += r; break;
            case 14: g += b; r += g; b += r; break;
            case 15: b += (g << 1); r += (g << 1); break;
        }
        return static_cast<uint32_t>(b) | (static_cast<uint32_t>(g) << 8) |
               (static_cast<uint32_t>(r) << 16) | (static_cast<uint32_t>(a) << 24);
    };

    auto medChannel = [](uint8_t a, uint8_t b, uint8_t c) -> uint8_t {
        int maxAB = std::max(a, b);
        int minAB = std::min(a, b);
        if (c >= maxAB) return static_cast<uint8_t>(minAB);
        if (c <= minAB) return static_cast<uint8_t>(maxAB);
        return static_cast<uint8_t>(a + b - c);
    };

    auto medPixel = [&](uint32_t a, uint32_t b, uint32_t c) -> uint32_t {
        uint8_t r0 = medChannel(a & 0xFF, b & 0xFF, c & 0xFF);
        uint8_t r1 = medChannel((a >> 8) & 0xFF, (b >> 8) & 0xFF, (c >> 8) & 0xFF);
        uint8_t r2 = medChannel((a >> 16) & 0xFF, (b >> 16) & 0xFF, (c >> 16) & 0xFF);
        uint8_t r3 = medChannel((a >> 24) & 0xFF, (b >> 24) & 0xFF, (c >> 24) & 0xFF);
        return static_cast<uint32_t>(r0) | (static_cast<uint32_t>(r1) << 8) |
               (static_cast<uint32_t>(r2) << 16) | (static_cast<uint32_t>(r3) << 24);
    };

    auto avgPixel = [](uint32_t a, uint32_t b) -> uint32_t {
        uint8_t r0 = static_cast<uint8_t>((((a & 0xFF) + (b & 0xFF)) >> 1));
        uint8_t r1 = static_cast<uint8_t>(((((a >> 8) & 0xFF) + ((b >> 8) & 0xFF)) >> 1));
        uint8_t r2 = static_cast<uint8_t>(((((a >> 16) & 0xFF) + ((b >> 16) & 0xFF)) >> 1));
        uint8_t r3 = static_cast<uint8_t>(((((a >> 24) & 0xFF) + ((b >> 24) & 0xFF)) >> 1));
        return static_cast<uint32_t>(r0) | (static_cast<uint32_t>(r1) << 8) |
               (static_cast<uint32_t>(r2) << 16) | (static_cast<uint32_t>(r3) << 24);
    };

    auto addBytes = [](uint32_t x, uint32_t y) -> uint32_t {
        uint8_t r0 = static_cast<uint8_t>((x & 0xFF) + (y & 0xFF));
        uint8_t r1 = static_cast<uint8_t>(((x >> 8) & 0xFF) + ((y >> 8) & 0xFF));
        uint8_t r2 = static_cast<uint8_t>(((x >> 16) & 0xFF) + ((y >> 16) & 0xFF));
        uint8_t r3 = static_cast<uint8_t>(((x >> 24) & 0xFF) + ((y >> 24) & 0xFF));
        return static_cast<uint32_t>(r0) | (static_cast<uint32_t>(r1) << 8) |
               (static_cast<uint32_t>(r2) << 16) | (static_cast<uint32_t>(r3) << 24);
    };

    std::vector<uint8_t> bgra(static_cast<size_t>(width) * height * 4, 0);
    std::vector<uint32_t> pixelBuf(static_cast<size_t>(width) * kHBlockSize, 0);
    std::vector<uint32_t> prevLine(width, 0);

    for (uint32_t y = 0; y < height; y += kHBlockSize) {
        uint32_t yLim = std::min<uint32_t>(y + kHBlockSize, height);
        uint32_t curH = yLim - y;
        std::fill(pixelBuf.begin(), pixelBuf.end(), 0);
        size_t pxCount = static_cast<size_t>(width) * curH;

        for (uint8_t c = 0; c < colors; ++c) {
            if (pos + 4 > remain) return {};
            uint32_t bitLen = ReadLE32(p + pos);
            pos += 4;
            int method = static_cast<int>((bitLen >> 30) & 3);
            bitLen &= 0x3FFFFFFFu;
            uint32_t byteLen = (bitLen + 7) / 8;
            if (pos + byteLen > remain) return {};
            if (method == 0) {
                decodeGolombLine(reinterpret_cast<uint8_t*>(pixelBuf.data()) + c, pxCount, p + pos, byteLen);
            }
            pos += byteLen;
        }

        const uint8_t* ftRow = filterTypes.data() + static_cast<size_t>(y / kHBlockSize) * xBlockCount;
        for (uint32_t yy = 0; yy < curH; ++yy) {
            uint32_t* curLine = reinterpret_cast<uint32_t*>(bgra.data() + static_cast<size_t>(y + yy) * width * 4);
            const uint32_t* srcRow = pixelBuf.data() + static_cast<size_t>(yy) * width;
            uint32_t x = 0;
            uint32_t prevPx = 0;
            uint32_t prevUp = 0;
            for (uint32_t bx = 0; bx < xBlockCount; ++bx) {
                uint8_t ft = ftRow[bx];
                int filterCode = ft >> 1;
                bool useAvg = (ft & 1) != 0;
                uint32_t bw = (bx < mainCount) ? kWBlockSize : fraction;
                for (uint32_t k = 0; k < bw && x < width; ++k, ++x) {
                    uint32_t up = prevLine[x];
                    uint32_t pred = useAvg ? avgPixel(prevPx, up) : medPixel(prevPx, up, prevUp);
                    uint32_t resid = applyColorFilter(srcRow[x], filterCode);
                    uint32_t px = addBytes(pred, resid);
                    if (colors == 3) {
                        px = (px & 0x00FFFFFFu) | 0xFF000000u;
                    } else if (colors == 1) {
                        uint8_t lum = px & 0xFF;
                        px = static_cast<uint32_t>(lum) | (static_cast<uint32_t>(lum) << 8) |
                             (static_cast<uint32_t>(lum) << 16) | 0xFF000000u;
                    }
                    curLine[x] = px;
                    prevUp = up;
                    prevPx = px;
                }
            }
            std::memcpy(prevLine.data(), curLine, static_cast<size_t>(width) * sizeof(uint32_t));
        }
    }

    return EncodeBgraToBmp(bgra, width, height);
}

} // namespace

// Kirikiri TLG5.0 / TLG6.0 (+ TLG0.0 SDS wrapper) decoder -> 32-bit BGRA BMP bytes for native ArkUI Image display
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

    // Dispatch TLG6.0 (modern KirikiriZ / Yuzusoft CGs & sprites)
    if (remain >= 36 && std::memcmp(p, "TLG6.0\x00raw\x1a", 11) == 0) {
        return DecodeTlg6ToBmp(p, remain);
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

    return EncodeBgraToBmp(bgra, width, height);
}

// =========================================================================
// 4. Native Text Auto-Decoder (UTF-16LE / UTF-16BE / UTF-8 BOM)
// =========================================================================
std::string ArchiveReader::DecodeTextAuto(const uint8_t* data, size_t len) {
    if (data == nullptr || len == 0) return {};
    // UTF-8 BOM
    if (len >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF) {
        return std::string(reinterpret_cast<const char*>(data + 3), len - 3);
    }
    // UTF-16LE BOM
    if (len >= 2 && data[0] == 0xFF && data[1] == 0xFE) {
        return Utf16LeToUtf8(data + 2, (len - 2) / 2);
    }
    // UTF-16BE BOM
    if (len >= 2 && data[0] == 0xFE && data[1] == 0xFF) {
        std::string out;
        size_t chars = (len - 2) / 2;
        out.reserve(chars * 2);
        for (size_t i = 0; i < chars; ++i) {
            uint16_t cp = ReadBE16(data + 2 + i * 2);
            if (cp <= 0x7F) out.push_back(static_cast<char>(cp));
            else if (cp <= 0x7FF) {
                out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
                out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
            } else {
                out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
                out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
                out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
            }
        }
        return out;
    }
    // Heuristic UTF-16LE without BOM (many ASCII bytes interleaved with 0x00)
    if (len >= 8 && (len % 2 == 0)) {
        size_t sample = std::min<size_t>(len, 128);
        size_t oddZeros = 0, evenZeros = 0;
        for (size_t i = 0; i + 1 < sample; i += 2) {
            if (data[i] == 0) evenZeros++;
            if (data[i + 1] == 0) oddZeros++;
        }
        if (oddZeros > sample / 8 && evenZeros == 0) {
            return Utf16LeToUtf8(data, len / 2);
        }
    }
    return std::string(reinterpret_cast<const char*>(data), len);
}

// =========================================================================
// 5. ONScripter nscript.dat XOR 0x84 Decoder
// =========================================================================
std::string ArchiveReader::DecodeNscriptDat(const uint8_t* data, size_t len) {
    if (data == nullptr || len == 0) return {};
    std::vector<uint8_t> decoded(len);
    for (size_t i = 0; i < len; ++i) {
        decoded[i] = data[i] ^ 0x84;
    }
    return DecodeTextAuto(decoded.data(), decoded.size());
}

// =========================================================================
// 6. KirikiriZ / M2 Emote MDF + PSB (.scn) Binary Scenario Parser -> KAG3
// =========================================================================
namespace {

struct PsbNode {
    enum Kind { P_NULL, P_BOOL, P_INT, P_STR, P_ARRAY, P_OBJECT };
    Kind kind = P_NULL;
    bool boolVal = false;
    int64_t intVal = 0;
    std::string strVal;
    std::vector<PsbNode> arrVal;
    std::vector<std::pair<std::string, PsbNode>> objVal;

    const PsbNode* Get(const std::string& key) const {
        if (kind != P_OBJECT) return nullptr;
        for (const auto& kv : objVal) {
            if (kv.first == key) return &kv.second;
        }
        return nullptr;
    }
};

class PsbReader {
public:
    explicit PsbReader(const uint8_t* d, size_t l) : data_(d), len_(l) {}

    bool ParseRoot(PsbNode& outRoot) {
        if (len_ < 44 || std::memcmp(data_, "PSB\0", 4) != 0) return false;
        uint16_t version = ReadLE16(data_ + 4);
        if (version < 2 || version > 4) return false;
        uint32_t namesOff = ReadLE32(data_ + 12);
        uint32_t stringsOff = ReadLE32(data_ + 16);
        uint32_t stringsDataOff = ReadLE32(data_ + 20);
        uint32_t rootOff = ReadLE32(data_ + 36);
        if (namesOff >= len_ || stringsOff >= len_ || stringsDataOff >= len_ || rootOff >= len_) {
            return false;
        }
        if (!LoadNames(namesOff)) return false;
        if (!LoadStrings(stringsOff, stringsDataOff)) return false;
        size_t pos = rootOff;
        return ReadValue(pos, outRoot, 0);
    }

private:
    const uint8_t* data_;
    size_t len_;
    std::vector<std::string> names_;
    std::vector<std::string> strings_;

    uint64_t ReadUIntN(size_t& pos, size_t nBytes) const {
        if (pos + nBytes > len_) return 0;
        uint64_t v = 0;
        for (size_t i = 0; i < nBytes; ++i) {
            v |= static_cast<uint64_t>(data_[pos + i]) << (i * 8);
        }
        pos += nBytes;
        return v;
    }

    int64_t ReadSIntN(size_t& pos, size_t nBytes) const {
        if (nBytes == 0 || pos + nBytes > len_) return 0;
        uint64_t u = ReadUIntN(pos, nBytes);
        if (nBytes < 8 && (u & (1ULL << (nBytes * 8 - 1)))) {
            u |= (~0ULL << (nBytes * 8));
        }
        return static_cast<int64_t>(u);
    }

    bool ReadIntArray(size_t& pos, std::vector<uint64_t>& out) const {
        if (pos >= len_) return false;
        uint8_t countType = data_[pos++];
        if (countType < 0x0D || countType > 0x10) return false;
        uint64_t count = ReadUIntN(pos, countType - 0x0C);
        if (pos >= len_ || count > 2000000) return false;
        uint8_t elemType = data_[pos++];
        if (elemType < 0x0D || elemType > 0x10) return false;
        size_t elemSize = elemType - 0x0C;
        if (pos + count * elemSize > len_) return false;
        out.resize(static_cast<size_t>(count));
        for (size_t i = 0; i < count; ++i) {
            out[i] = ReadUIntN(pos, elemSize);
        }
        return true;
    }

    bool LoadNames(size_t off) {
        size_t pos = off;
        std::vector<uint64_t> offsets, parents, values;
        if (!ReadIntArray(pos, offsets)) return false;
        if (!ReadIntArray(pos, parents)) return false;
        if (!ReadIntArray(pos, values)) return false;
        names_.resize(values.size());
        for (size_t i = 0; i < values.size(); ++i) {
            std::string rev;
            uint64_t node = values[i];
            int guard = 0;
            while (node < parents.size() && parents[node] != 0 && guard++ < 256) {
                uint64_t parent = parents[node];
                if (parent >= offsets.size()) break;
                uint64_t ch = node - offsets[parent];
                if (ch > 0 && ch < 128) rev.push_back(static_cast<char>(ch));
                node = parent;
            }
            std::reverse(rev.begin(), rev.end());
            names_[i] = std::move(rev);
        }
        return true;
    }

    bool LoadStrings(size_t off, size_t dataOff) {
        size_t pos = off;
        std::vector<uint64_t> strOffsets;
        if (!ReadIntArray(pos, strOffsets)) return false;
        strings_.resize(strOffsets.size());
        for (size_t i = 0; i < strOffsets.size(); ++i) {
            size_t sStart = dataOff + static_cast<size_t>(strOffsets[i]);
            if (sStart >= len_) continue;
            size_t sEnd = sStart;
            while (sEnd < len_ && data_[sEnd] != 0) sEnd++;
            strings_[i].assign(reinterpret_cast<const char*>(data_ + sStart), sEnd - sStart);
        }
        return true;
    }

    bool ReadValue(size_t& pos, PsbNode& out, int depth) const {
        if (pos >= len_ || depth > 24) return false;
        uint8_t t = data_[pos++];
        if (t == 0x01) { out.kind = PsbNode::P_NULL; return true; }
        if (t == 0x02) { out.kind = PsbNode::P_BOOL; out.boolVal = true; return true; }
        if (t == 0x03) { out.kind = PsbNode::P_BOOL; out.boolVal = false; return true; }
        if (t == 0x04) { out.kind = PsbNode::P_INT; out.intVal = 0; return true; }
        if (t >= 0x05 && t <= 0x0C) {
            out.kind = PsbNode::P_INT;
            out.intVal = ReadSIntN(pos, t - 0x04);
            return true;
        }
        if (t >= 0x15 && t <= 0x18) {
            uint64_t idx = ReadUIntN(pos, t - 0x14);
            out.kind = PsbNode::P_STR;
            if (idx < strings_.size()) out.strVal = strings_[static_cast<size_t>(idx)];
            return true;
        }
        if (t >= 0x19 && t <= 0x1C) {
            ReadUIntN(pos, t - 0x18); // resource/chunk index
            out.kind = PsbNode::P_NULL;
            return true;
        }
        if (t == 0x1D) { out.kind = PsbNode::P_INT; out.intVal = 0; return true; }
        if (t == 0x1E) { pos += 4; out.kind = PsbNode::P_INT; return true; }
        if (t == 0x1F) { pos += 8; out.kind = PsbNode::P_INT; return true; }
        if (t == 0x20) {
            std::vector<uint64_t> elemOffs;
            if (!ReadIntArray(pos, elemOffs)) return false;
            size_t base = pos;
            out.kind = PsbNode::P_ARRAY;
            out.arrVal.reserve(elemOffs.size());
            for (uint64_t eo : elemOffs) {
                size_t p = base + static_cast<size_t>(eo);
                PsbNode elem;
                if (ReadValue(p, elem, depth + 1)) {
                    out.arrVal.push_back(std::move(elem));
                }
            }
            return true;
        }
        if (t == 0x21) {
            std::vector<uint64_t> keyIds, valOffs;
            if (!ReadIntArray(pos, keyIds)) return false;
            if (!ReadIntArray(pos, valOffs)) return false;
            size_t base = pos;
            out.kind = PsbNode::P_OBJECT;
            size_t count = std::min(keyIds.size(), valOffs.size());
            out.objVal.reserve(count);
            for (size_t i = 0; i < count; ++i) {
                std::string k = (keyIds[i] < names_.size()) ? names_[static_cast<size_t>(keyIds[i])] : "";
                size_t p = base + static_cast<size_t>(valOffs[i]);
                PsbNode val;
                if (ReadValue(p, val, depth + 1)) {
                    out.objVal.emplace_back(std::move(k), std::move(val));
                }
            }
            return true;
        }
        return false;
    }
};

} // namespace

std::string ArchiveReader::ParsePsbScenarioToKag(const uint8_t* data, size_t len) {
    if (data == nullptr || len < 16) return {};
    std::vector<uint8_t> psbBuf;
    const uint8_t* rawPtr = data;
    size_t rawLen = len;

    // Unwrap MDF (zlib compressed PSB) if header is "mdf\0"
    if (std::memcmp(data, "mdf\0", 4) == 0 && len > 8) {
        psbBuf = SteamCrypto::DecompressZlibOrGzip(data + 8, len - 8);
        if (psbBuf.empty()) return {};
        rawPtr = psbBuf.data();
        rawLen = psbBuf.size();
    }

    PsbReader reader(rawPtr, rawLen);
    PsbNode root;
    if (!reader.ParseRoot(root)) return {};

    std::ostringstream kag;
    kag << "*start\n";
    const PsbNode* scenes = root.Get("scenes");
    if (scenes == nullptr || scenes->kind != PsbNode::P_ARRAY) {
        return {};
    }

    int emittedLines = 0;
    for (size_t si = 0; si < scenes->arrVal.size(); ++si) {
        const PsbNode& sc = scenes->arrVal[si];
        if (sc.kind != PsbNode::P_OBJECT) continue;

        const PsbNode* labelNode = sc.Get("label");
        if (labelNode != nullptr && labelNode->kind == PsbNode::P_STR && !labelNode->strVal.empty()) {
            kag << "*" << labelNode->strVal << "\n";
        } else {
            kag << "*scene_" << si << "\n";
        }

        const PsbNode* texts = sc.Get("texts");
        if (texts != nullptr && texts->kind == PsbNode::P_ARRAY) {
            for (const auto& entry : texts->arrVal) {
                if (entry.kind != PsbNode::P_ARRAY || entry.arrVal.empty()) continue;
                std::string speaker;
                std::string body;
                std::string voice;
                // KrkrZ PSB texts tuple: [speakerKey, displayName, textBody, voiceArray...]
                if (entry.arrVal.size() >= 2 && entry.arrVal[1].kind == PsbNode::P_STR && !entry.arrVal[1].strVal.empty()) {
                    speaker = entry.arrVal[1].strVal;
                } else if (entry.arrVal[0].kind == PsbNode::P_STR) {
                    speaker = entry.arrVal[0].strVal;
                }
                if (entry.arrVal.size() >= 3 && entry.arrVal[2].kind == PsbNode::P_STR) {
                    body = entry.arrVal[2].strVal;
                } else if (entry.arrVal.size() >= 2 && entry.arrVal[1].kind == PsbNode::P_STR) {
                    body = entry.arrVal[1].strVal;
                }
                // Extract voice asset if present in element 3
                if (entry.arrVal.size() >= 4 && entry.arrVal[3].kind == PsbNode::P_ARRAY && !entry.arrVal[3].arrVal.empty()) {
                    const auto& v0 = entry.arrVal[3].arrVal[0];
                    if (v0.kind == PsbNode::P_OBJECT) {
                        const PsbNode* vFile = v0.Get("voice");
                        if (vFile != nullptr && vFile->kind == PsbNode::P_STR) voice = vFile->strVal;
                    }
                }
                // Strip Kirikiri inline ruby/control escape tags (%...;) and normalize newlines
                std::string cleanBody;
                cleanBody.reserve(body.size());
                for (char c : body) {
                    if (c == '\r' || c == '\n') cleanBody.push_back(' ');
                    else cleanBody.push_back(c);
                }
                if (!voice.empty()) {
                    kag << "[voice storage=\"" << voice << "\"]\n";
                }
                if (!cleanBody.empty()) {
                    if (!speaker.empty()) {
                        kag << "【" << speaker << "】" << cleanBody << "[p]\n";
                    } else {
                        kag << cleanBody << "[p]\n";
                    }
                    emittedLines++;
                }
            }
        }

        const PsbNode* selects = sc.Get("selects");
        if (selects != nullptr && selects->kind == PsbNode::P_ARRAY && !selects->arrVal.empty()) {
            for (const auto& sel : selects->arrVal) {
                if (sel.kind != PsbNode::P_OBJECT) continue;
                const PsbNode* tNode = sel.Get("text");
                const PsbNode* lblNode = sel.Get("label");
                if (tNode != nullptr && tNode->kind == PsbNode::P_STR && !tNode->strVal.empty()) {
                    std::string target = (lblNode != nullptr && lblNode->kind == PsbNode::P_STR) ? lblNode->strVal : "scene_0";
                    kag << "[choice text=\"" << tNode->strVal << "\" target=\"*" << target << "\"]\n";
                }
            }
            kag << "[s]\n";
        }
    }

    if (emittedLines == 0) return {};
    kag << "[end]\n";
    return kag.str();
}

// =========================================================================
// 6B. Ren'Py Compiled .rpyc (RENPY RPC2 + Pickle AST) Safe Decompiler -> .rpy
// =========================================================================
namespace {

struct RpycVal {
    enum Kind { V_NONE, V_BOOL, V_INT, V_STR, V_SEQ, V_DICT, V_OBJ, V_MARK };
    Kind kind = V_NONE;
    bool boolVal = false;
    int64_t intVal = 0;
    std::string strVal; // Also stores class name for V_OBJ
    std::vector<RpycVal> seqVal;
    std::vector<std::pair<std::string, RpycVal>> dictVal;

    const RpycVal* GetAttr(const std::string& key) const {
        for (const auto& kv : dictVal) {
            if (kv.first == key) return &kv.second;
        }
        return nullptr;
    }
};

bool ParseRpycPickleAst(const std::vector<uint8_t>& buf, RpycVal& outRoot) {
    std::vector<RpycVal> stack;
    std::unordered_map<uint32_t, RpycVal> memo;
    size_t pos = 0;
    size_t ops = 0;

    auto pop = [&]() -> RpycVal {
        if (stack.empty()) return RpycVal{};
        RpycVal v = std::move(stack.back());
        stack.pop_back();
        return v;
    };

    auto popToMark = [&]() -> std::vector<RpycVal> {
        std::vector<RpycVal> items;
        while (!stack.empty() && stack.back().kind != RpycVal::V_MARK) {
            items.push_back(std::move(stack.back()));
            stack.pop_back();
        }
        if (!stack.empty() && stack.back().kind == RpycVal::V_MARK) {
            stack.pop_back();
        }
        std::reverse(items.begin(), items.end());
        return items;
    };

    auto readLine = [&]() -> std::string {
        size_t start = pos;
        while (pos < buf.size() && buf[pos] != '\n') pos++;
        std::string s(reinterpret_cast<const char*>(buf.data() + start), pos - start);
        if (pos < buf.size()) pos++;
        if (!s.empty() && s.back() == '\r') s.pop_back();
        return s;
    };

    while (pos < buf.size() && ops++ < 500000) {
        uint8_t op = buf[pos++];
        switch (op) {
            case 0x80: if (pos < buf.size()) pos++; break; // PROTO
            case 0x95: pos += 8; break; // FRAME
            case '(': { RpycVal m; m.kind = RpycVal::V_MARK; stack.push_back(std::move(m)); break; }
            case 'N': { stack.push_back(RpycVal{}); break; }
            case 0x88: { RpycVal b; b.kind = RpycVal::V_BOOL; b.boolVal = true; stack.push_back(std::move(b)); break; }
            case 0x89: { RpycVal b; b.kind = RpycVal::V_BOOL; b.boolVal = false; stack.push_back(std::move(b)); break; }
            case '}': { RpycVal d; d.kind = RpycVal::V_DICT; stack.push_back(std::move(d)); break; }
            case ']': { RpycVal l; l.kind = RpycVal::V_SEQ; stack.push_back(std::move(l)); break; }
            case ')': { RpycVal t; t.kind = RpycVal::V_SEQ; stack.push_back(std::move(t)); break; }
            case 'K': {
                if (pos >= buf.size()) return false;
                RpycVal v; v.kind = RpycVal::V_INT; v.intVal = buf[pos++];
                stack.push_back(std::move(v));
                break;
            }
            case 'M': {
                if (pos + 2 > buf.size()) return false;
                RpycVal v; v.kind = RpycVal::V_INT; v.intVal = ReadLE16(buf.data() + pos);
                pos += 2;
                stack.push_back(std::move(v));
                break;
            }
            case 'J': {
                if (pos + 4 > buf.size()) return false;
                RpycVal v; v.kind = RpycVal::V_INT; v.intVal = static_cast<int32_t>(ReadLE32(buf.data() + pos));
                pos += 4;
                stack.push_back(std::move(v));
                break;
            }
            case 'G': { // BINFLOAT (8 bytes)
                if (pos + 8 > buf.size()) return false;
                pos += 8;
                stack.push_back(RpycVal{});
                break;
            }
            case 0x8A: { // LONG1
                if (pos >= buf.size()) return false;
                uint8_t n = buf[pos++];
                if (pos + n > buf.size()) return false;
                int64_t val = 0;
                for (uint8_t i = 0; i < n && i < 8; ++i) val |= static_cast<int64_t>(buf[pos + i]) << (i * 8);
                pos += n;
                RpycVal v; v.kind = RpycVal::V_INT; v.intVal = val;
                stack.push_back(std::move(v));
                break;
            }
            case 0x8C: // SHORT_BINUNICODE
            case 'C':  // SHORT_BINBYTES
            case 'U': { // SHORT_BINSTRING
                if (pos >= buf.size()) return false;
                uint8_t n = buf[pos++];
                if (pos + n > buf.size()) return false;
                RpycVal v; v.kind = RpycVal::V_STR;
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
                RpycVal v; v.kind = RpycVal::V_STR;
                v.strVal.assign(reinterpret_cast<const char*>(buf.data() + pos), n);
                pos += n;
                stack.push_back(std::move(v));
                break;
            }
            case 0x8D: // BINUNICODE8
            case 0x8E: { // BINBYTES8
                if (pos + 8 > buf.size()) return false;
                uint64_t n = ReadLE64(buf.data() + pos);
                pos += 8;
                if (n > 8 * 1024 * 1024 || pos + n > buf.size()) return false;
                RpycVal v; v.kind = RpycVal::V_STR;
                v.strVal.assign(reinterpret_cast<const char*>(buf.data() + pos), static_cast<size_t>(n));
                pos += static_cast<size_t>(n);
                stack.push_back(std::move(v));
                break;
            }
            case 0x85: { auto a = pop(); RpycVal t; t.kind = RpycVal::V_SEQ; t.seqVal.push_back(std::move(a)); stack.push_back(std::move(t)); break; }
            case 0x86: { auto b = pop(); auto a = pop(); RpycVal t; t.kind = RpycVal::V_SEQ; t.seqVal.push_back(std::move(a)); t.seqVal.push_back(std::move(b)); stack.push_back(std::move(t)); break; }
            case 0x87: { auto c = pop(); auto b = pop(); auto a = pop(); RpycVal t; t.kind = RpycVal::V_SEQ; t.seqVal.push_back(std::move(a)); t.seqVal.push_back(std::move(b)); t.seqVal.push_back(std::move(c)); stack.push_back(std::move(t)); break; }
            case 't': { RpycVal t; t.kind = RpycVal::V_SEQ; t.seqVal = popToMark(); stack.push_back(std::move(t)); break; }
            case 'l': { RpycVal l; l.kind = RpycVal::V_SEQ; l.seqVal = popToMark(); stack.push_back(std::move(l)); break; }
            case 'd': {
                auto items = popToMark();
                RpycVal d; d.kind = RpycVal::V_DICT;
                for (size_t i = 0; i + 1 < items.size(); i += 2) {
                    d.dictVal.emplace_back(items[i].strVal, std::move(items[i + 1]));
                }
                stack.push_back(std::move(d));
                break;
            }
            case 'a': {
                auto item = pop();
                if (!stack.empty() && stack.back().kind == RpycVal::V_SEQ) stack.back().seqVal.push_back(std::move(item));
                break;
            }
            case 'e': {
                auto items = popToMark();
                if (!stack.empty() && stack.back().kind == RpycVal::V_SEQ) {
                    for (auto& it : items) stack.back().seqVal.push_back(std::move(it));
                }
                break;
            }
            case 's': {
                auto val = pop(); auto key = pop();
                if (!stack.empty() && (stack.back().kind == RpycVal::V_DICT || stack.back().kind == RpycVal::V_OBJ)) {
                    stack.back().dictVal.emplace_back(key.strVal, std::move(val));
                }
                break;
            }
            case 'u': {
                auto items = popToMark();
                if (!stack.empty() && (stack.back().kind == RpycVal::V_DICT || stack.back().kind == RpycVal::V_OBJ)) {
                    for (size_t i = 0; i + 1 < items.size(); i += 2) {
                        stack.back().dictVal.emplace_back(items[i].strVal, std::move(items[i + 1]));
                    }
                }
                break;
            }
            case 'q': {
                if (pos >= buf.size()) return false;
                uint32_t idx = buf[pos++];
                if (!stack.empty()) memo[idx] = stack.back();
                break;
            }
            case 'r': {
                if (pos + 4 > buf.size()) return false;
                uint32_t idx = ReadLE32(buf.data() + pos);
                pos += 4;
                if (!stack.empty()) memo[idx] = stack.back();
                break;
            }
            case 0x94: {
                uint32_t idx = static_cast<uint32_t>(memo.size());
                if (!stack.empty()) memo[idx] = stack.back();
                break;
            }
            case 'h': {
                if (pos >= buf.size()) return false;
                uint32_t idx = buf[pos++];
                stack.push_back(memo[idx]);
                break;
            }
            case 'j': {
                if (pos + 4 > buf.size()) return false;
                uint32_t idx = ReadLE32(buf.data() + pos);
                pos += 4;
                stack.push_back(memo[idx]);
                break;
            }
            case 'c': { // GLOBAL
                std::string mod = readLine();
                std::string cls = readLine();
                RpycVal g; g.kind = RpycVal::V_OBJ; g.strVal = mod + "." + cls;
                stack.push_back(std::move(g));
                break;
            }
            case 0x93: { // STACK_GLOBAL
                auto cls = pop(); auto mod = pop();
                RpycVal g; g.kind = RpycVal::V_OBJ; g.strVal = mod.strVal + "." + cls.strVal;
                stack.push_back(std::move(g));
                break;
            }
            case 0x81: // NEWOBJ
            case 'R': { // REDUCE
                auto args = pop();
                auto cls = pop();
                RpycVal inst;
                inst.kind = RpycVal::V_OBJ;
                inst.strVal = cls.strVal;
                if (args.kind == RpycVal::V_SEQ) inst.seqVal = std::move(args.seqVal);
                stack.push_back(std::move(inst));
                break;
            }
            case 0x92: { // NEWOBJ_EX
                auto kwargs = pop(); auto args = pop(); auto cls = pop();
                (void)kwargs;
                RpycVal inst;
                inst.kind = RpycVal::V_OBJ;
                inst.strVal = cls.strVal;
                if (args.kind == RpycVal::V_SEQ) inst.seqVal = std::move(args.seqVal);
                stack.push_back(std::move(inst));
                break;
            }
            case 'b': { // BUILD
                auto state = pop();
                if (!stack.empty()) {
                    RpycVal& obj = stack.back();
                    if (state.kind == RpycVal::V_DICT) {
                        for (auto& kv : state.dictVal) obj.dictVal.push_back(std::move(kv));
                    } else if (state.kind == RpycVal::V_SEQ && !state.seqVal.empty()) {
                        for (auto& part : state.seqVal) {
                            if (part.kind == RpycVal::V_DICT) {
                                for (auto& kv : part.dictVal) obj.dictVal.push_back(std::move(kv));
                            }
                        }
                    }
                }
                break;
            }
            case '0': pop(); break; // POP
            case '1': popToMark(); break; // POP_MARK
            case '2': if (!stack.empty()) stack.push_back(stack.back()); break; // DUP
            case 'I': {
                std::string s = readLine();
                RpycVal v; v.kind = RpycVal::V_INT;
                try { v.intVal = std::stoll(s); } catch (...) {}
                stack.push_back(std::move(v));
                break;
            }
            case 'S':
            case 'V': {
                RpycVal v; v.kind = RpycVal::V_STR; v.strVal = readLine();
                stack.push_back(std::move(v));
                break;
            }
            case '.': { // STOP
                if (!stack.empty()) {
                    outRoot = std::move(stack.back());
                    return true;
                }
                return false;
            }
            default:
                // Safely bail on unsupported exotic opcodes without crashing
                if (!stack.empty()) {
                    outRoot = std::move(stack.back());
                    return true;
                }
                return false;
        }
    }
    return false;
}

std::string EscapeRpyQuotes(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 8);
    for (char c : s) {
        if (c == '"') out += "\\\"";
        else if (c == '\n') out += "\\n";
        else if (c == '\r') {}
        else out.push_back(c);
    }
    return out;
}

void EmitRpycAstNode(const RpycVal& node, std::ostringstream& out, int& emitted, int depth) {
    if (depth > 20 || emitted > 12000) return;
    if (node.kind == RpycVal::V_SEQ) {
        for (const auto& ch : node.seqVal) {
            EmitRpycAstNode(ch, out, emitted, depth + 1);
        }
        return;
    }
    if (node.kind != RpycVal::V_OBJ) return;

    const std::string& cls = node.strVal;
    if (cls.find(".Label") != std::string::npos) {
        const auto* name = node.GetAttr("name");
        if (name != nullptr && name->kind == RpycVal::V_STR && !name->strVal.empty()) {
            out << "label " << name->strVal << ":\n";
        }
        const auto* block = node.GetAttr("block");
        if (block != nullptr) EmitRpycAstNode(*block, out, emitted, depth + 1);
    } else if (cls.find(".Say") != std::string::npos) {
        const auto* who = node.GetAttr("who");
        const auto* what = node.GetAttr("what");
        if (what != nullptr && what->kind == RpycVal::V_STR && !what->strVal.empty()) {
            if (who != nullptr && who->kind == RpycVal::V_STR && !who->strVal.empty()) {
                out << "    " << who->strVal << " \"" << EscapeRpyQuotes(what->strVal) << "\"\n";
            } else {
                out << "    \"" << EscapeRpyQuotes(what->strVal) << "\"\n";
            }
            emitted++;
        }
    } else if (cls.find(".Scene") != std::string::npos || cls.find(".Show") != std::string::npos) {
        const auto* imspec = node.GetAttr("imspec");
        if (imspec != nullptr && imspec->kind == RpycVal::V_SEQ && !imspec->seqVal.empty()) {
            const auto& nameTuple = imspec->seqVal[0];
            std::string img;
            if (nameTuple.kind == RpycVal::V_SEQ) {
                for (size_t i = 0; i < nameTuple.seqVal.size(); ++i) {
                    if (nameTuple.seqVal[i].kind == RpycVal::V_STR) {
                        if (!img.empty()) img += " ";
                        img += nameTuple.seqVal[i].strVal;
                    }
                }
            }
            if (!img.empty()) {
                bool isScene = cls.find(".Scene") != std::string::npos;
                out << (isScene ? "    scene " : "    show ") << img << "\n";
                emitted++;
            }
        }
    } else if (cls.find(".Hide") != std::string::npos) {
        out << "    hide chara\n";
    } else if (cls.find(".Jump") != std::string::npos) {
        const auto* target = node.GetAttr("target");
        if (target != nullptr && target->kind == RpycVal::V_STR && !target->strVal.empty()) {
            out << "    jump " << target->strVal << "\n";
        }
    } else if (cls.find(".Call") != std::string::npos) {
        const auto* label = node.GetAttr("label");
        if (label != nullptr && label->kind == RpycVal::V_STR && !label->strVal.empty()) {
            out << "    call " << label->strVal << "\n";
        }
    } else if (cls.find(".Return") != std::string::npos) {
        out << "    return\n";
    } else if (cls.find(".Menu") != std::string::npos) {
        const auto* items = node.GetAttr("items");
        if (items != nullptr && items->kind == RpycVal::V_SEQ && !items->seqVal.empty()) {
            out << "    menu:\n";
            int idx = 0;
            for (const auto& it : items->seqVal) {
                if (it.kind == RpycVal::V_SEQ && !it.seqVal.empty() && it.seqVal[0].kind == RpycVal::V_STR) {
                    out << "        \"" << EscapeRpyQuotes(it.seqVal[0].strVal) << "\":\n";
                    out << "            jump menu_opt_" << emitted << "_" << idx << "\n";
                    idx++;
                }
            }
            idx = 0;
            for (const auto& it : items->seqVal) {
                if (it.kind == RpycVal::V_SEQ && it.seqVal.size() >= 3) {
                    out << "label menu_opt_" << emitted << "_" << idx << ":\n";
                    EmitRpycAstNode(it.seqVal[2], out, emitted, depth + 1);
                    idx++;
                }
            }
            emitted++;
        }
    } else if (cls.find(".UserStatement") != std::string::npos) {
        const auto* line = node.GetAttr("line");
        if (line != nullptr && line->kind == RpycVal::V_STR) {
            const std::string& s = line->strVal;
            if (s.rfind("play music", 0) == 0 || s.rfind("play sound", 0) == 0 ||
                s.rfind("stop music", 0) == 0 || s.rfind("voice ", 0) == 0) {
                out << "    " << s << "\n";
            }
        }
    } else if (cls.find(".If") != std::string::npos) {
        const auto* entries = node.GetAttr("entries");
        if (entries != nullptr && entries->kind == RpycVal::V_SEQ) {
            for (const auto& ent : entries->seqVal) {
                if (ent.kind == RpycVal::V_SEQ && ent.seqVal.size() >= 2) {
                    EmitRpycAstNode(ent.seqVal[1], out, emitted, depth + 1);
                }
            }
        }
    }
}

} // namespace

std::string ArchiveReader::ParseRpycScenarioToRpy(const uint8_t* data, size_t len) {
    if (data == nullptr || len < 16) return {};
    std::vector<uint8_t> pickleBytes;

    // RENPY RPC2 multi-slot header: "RENPY RPC2" (10 bytes) followed by [slot:u32, start:u32, length:u32]...
    if (len >= 22 && std::memcmp(data, "RENPY RPC2", 10) == 0) {
        size_t pos = 10;
        while (pos + 12 <= len) {
            uint32_t slot = ReadLE32(data + pos);
            uint32_t start = ReadLE32(data + pos + 4);
            uint32_t slen = ReadLE32(data + pos + 8);
            pos += 12;
            if (slot == 0) break;
            if (slot == 1 && static_cast<size_t>(start) + slen <= len) {
                pickleBytes = SteamCrypto::DecompressZlibOrGzip(data + start, slen);
                break;
            }
        }
    } else {
        // Legacy rpyc v1: direct zlib stream
        pickleBytes = SteamCrypto::DecompressZlibOrGzip(data, len);
    }

    if (pickleBytes.empty()) return {};
    RpycVal root;
    if (!ParseRpycPickleAst(pickleBytes, root)) return {};

    std::ostringstream out;
    int emitted = 0;
    // Standard Ren'Py rpyc slot 1 root is tuple (metadata_dict, stmts_list)
    if (root.kind == RpycVal::V_SEQ && root.seqVal.size() >= 2) {
        EmitRpycAstNode(root.seqVal[1], out, emitted, 0);
    } else {
        EmitRpycAstNode(root, out, emitted, 0);
    }
    return emitted > 0 ? out.str() : std::string{};
}

// =========================================================================
// 7. Windows PE32 / PE32+ (.exe/.dll) Binary Analyzer for Wine Container
// =========================================================================
std::string ArchiveReader::InspectPeExecutable(const std::string& filePath) {
    std::ifstream ifs(filePath, std::ios::binary | std::ios::ate);
    if (!ifs.is_open()) {
        return "{\"valid\":false,\"error\":\"Unable to open executable\"}";
    }
    size_t fileSize = static_cast<size_t>(ifs.tellg());
    if (fileSize < 128) {
        return "{\"valid\":false,\"error\":\"File too small for Windows PE\"}";
    }
    size_t sampleLen = std::min<size_t>(fileSize, 512 * 1024);
    std::vector<uint8_t> buf(sampleLen);
    ifs.seekg(0);
    ifs.read(reinterpret_cast<char*>(buf.data()), static_cast<std::streamsize>(sampleLen));

    if (buf[0] != 'M' || buf[1] != 'Z') {
        return "{\"valid\":false,\"error\":\"Missing DOS MZ header\"}";
    }
    uint32_t peOff = ReadLE32(buf.data() + 60);
    if (peOff + 24 + 96 > sampleLen || std::memcmp(buf.data() + peOff, "PE\0\0", 4) != 0) {
        return "{\"valid\":false,\"error\":\"Invalid PE signature\"}";
    }

    uint16_t machine = ReadLE16(buf.data() + peOff + 4);
    uint16_t sections = ReadLE16(buf.data() + peOff + 6);
    uint16_t optMagic = ReadLE16(buf.data() + peOff + 24);
    uint16_t subsystem = ReadLE16(buf.data() + peOff + 24 + 68);

    std::string arch = "unknown";
    if (machine == 0x014C) arch = "x86 (Win32)";
    else if (machine == 0x8664) arch = "x86_64 (Win64)";
    else if (machine == 0xAA64) arch = "ARM64 (Windows)";

    std::string subStr = (subsystem == 2) ? "Windows GUI" : ((subsystem == 3) ? "Windows Console" : "Other");

    // Scan printable ASCII hints for engine / graphics DLL imports
    std::string sampleStr(reinterpret_cast<const char*>(buf.data()), sampleLen);
    std::string lowerSample = sampleStr;
    std::transform(lowerSample.begin(), lowerSample.end(), lowerSample.begin(), ::tolower);

    std::vector<std::string> hints;
    const char* probes[] = {
        "d3d9.dll", "d3d11.dll", "opengl32.dll", "dsound.dll", "xaudio2",
        "steam_api.dll", "steam_api64.dll", "unityplayer.dll", "krkr",
        "kirikiri", "siglusengine", "artemis", "ethornell", "python3",
        "nw.dll", "electron", "renpy"
    };
    for (const char* p : probes) {
        if (lowerSample.find(p) != std::string::npos) {
            hints.emplace_back(p);
        }
    }

    std::string backend = "wine_container";
    if (lowerSample.find("nw.dll") != std::string::npos || lowerSample.find("electron") != std::string::npos) {
        backend = "arkweb_native";
    } else if (lowerSample.find("krkr") != std::string::npos || lowerSample.find("kirikiri") != std::string::npos ||
               lowerSample.find("renpy") != std::string::npos || lowerSample.find("artemis") != std::string::npos ||
               lowerSample.find("ethornell") != std::string::npos) {
        backend = "native_core_or_wine";
    }

    std::ostringstream oss;
    oss << "{\"valid\":true,\"arch\":\"" << arch
        << "\",\"peFormat\":\"" << (optMagic == 0x20B ? "PE32+" : "PE32")
        << "\",\"subsystem\":\"" << subStr
        << "\",\"sections\":" << sections
        << ",\"fileSize\":" << fileSize
        << ",\"recommendedBackend\":\"" << backend
        << "\",\"detectedHints\":[";
    for (size_t i = 0; i < hints.size(); ++i) {
        if (i > 0) oss << ",";
        oss << "\"" << hints[i] << "\"";
    }
    oss << "]}";
    return oss.str();
}

} // namespace harmonygal
