#include "steam_crypto.h"
#include "thirdparty/zstd.h"

#include <algorithm>
#include <array>
#include <cstring>
#include <iomanip>
#include <sstream>
#include <stdexcept>
#include <zlib.h>

namespace harmonygal {

namespace {

static const uint8_t kSBox[256] = {
    0x63,0x7c,0x77,0x7b,0xf2,0x6b,0x6f,0xc5,0x30,0x01,0x67,0x2b,0xfe,0xd7,0xab,0x76,
    0xca,0x82,0xc9,0x7d,0xfa,0x59,0x47,0xf0,0xad,0xd4,0xa2,0xaf,0x9c,0xa4,0x72,0xc0,
    0xb7,0xfd,0x93,0x26,0x36,0x3f,0xf7,0xcc,0x34,0xa5,0xe5,0xf1,0x71,0xd8,0x31,0x15,
    0x04,0xc7,0x23,0xc3,0x18,0x96,0x05,0x9a,0x07,0x12,0x80,0xe2,0xeb,0x27,0xb2,0x75,
    0x09,0x83,0x2c,0x1a,0x1b,0x6e,0x5a,0xa0,0x52,0x3b,0xd6,0xb3,0x29,0xe3,0x2f,0x84,
    0x53,0xd1,0x00,0xed,0x20,0xfc,0xb1,0x5b,0x6a,0xcb,0xbe,0x39,0x4a,0x4c,0x58,0xcf,
    0xd0,0xef,0xaa,0xfb,0x43,0x4d,0x33,0x85,0x45,0xf9,0x02,0x7f,0x50,0x3c,0x9f,0xa8,
    0x51,0xa3,0x40,0x8f,0x92,0x9d,0x38,0xf5,0xbc,0xb6,0xda,0x21,0x10,0xff,0xf3,0xd2,
    0xcd,0x0c,0x13,0xec,0x5f,0x97,0x44,0x17,0xc4,0xa7,0x7e,0x3d,0x64,0x5d,0x19,0x73,
    0x60,0x81,0x4f,0xdc,0x22,0x2a,0x90,0x88,0x46,0xee,0xb8,0x14,0xde,0x5e,0x0b,0xdb,
    0xe0,0x32,0x3a,0x0a,0x49,0x06,0x24,0x5c,0xc2,0xd3,0xac,0x62,0x91,0x95,0xe4,0x79,
    0xe7,0xc8,0x37,0x6d,0x8d,0xd5,0x4e,0xa9,0x6c,0x56,0xf4,0xea,0x65,0x7a,0xae,0x08,
    0xba,0x78,0x25,0x2e,0x1c,0xa6,0xb4,0xc6,0xe8,0xdd,0x74,0x1f,0x4b,0xbd,0x8b,0x8a,
    0x70,0x3e,0xb5,0x66,0x48,0x03,0xf6,0x0e,0x61,0x35,0x57,0xb9,0x86,0xc1,0x1d,0x9e,
    0xe1,0xf8,0x98,0x11,0x69,0xd9,0x8e,0x94,0x9b,0x1e,0x87,0xe9,0xce,0x55,0x28,0xdf,
    0x8c,0xa1,0x89,0x0d,0xbf,0xe6,0x42,0x68,0x41,0x99,0x2d,0x0f,0xb0,0x54,0xbb,0x16
};

static const uint8_t kInvSBox[256] = {
    0x52,0x09,0x6a,0xd5,0x30,0x36,0xa5,0x38,0xbf,0x40,0xa3,0x9e,0x81,0xf3,0xd7,0xfb,
    0x7c,0xe3,0x39,0x82,0x9b,0x2f,0xff,0x87,0x34,0x8e,0x43,0x44,0xc4,0xde,0xe9,0xcb,
    0x54,0x7b,0x94,0x32,0xa6,0xc2,0x23,0x3d,0xee,0x4c,0x95,0x0b,0x42,0xfa,0xc3,0x4e,
    0x08,0x2e,0xa1,0x66,0x28,0xd9,0x24,0xb2,0x76,0x5b,0xa2,0x49,0x6d,0x8b,0xd1,0x25,
    0x72,0xf8,0xf6,0x64,0x86,0x68,0x98,0x16,0xd4,0xa4,0x5c,0xcc,0x5d,0x65,0xb6,0x92,
    0x6c,0x70,0x48,0x50,0xfd,0xed,0xb9,0xda,0x5e,0x15,0x46,0x57,0xa7,0x8d,0x9d,0x84,
    0x90,0xd8,0xab,0x00,0x8c,0xbc,0xd3,0x0a,0xf7,0xe4,0x58,0x05,0xb8,0xb3,0x45,0x06,
    0xd0,0x2c,0x1e,0x8f,0xca,0x3f,0x0f,0x02,0xc1,0xaf,0xbd,0x03,0x01,0x13,0x8a,0x6b,
    0x3a,0x91,0x11,0x41,0x4f,0x67,0xdc,0xea,0x97,0xf2,0xcf,0xce,0xf0,0xb4,0xe6,0x73,
    0x96,0xac,0x74,0x22,0xe7,0xad,0x35,0x85,0xe2,0xf9,0x37,0xe8,0x1c,0x75,0xdf,0x6e,
    0x47,0xf1,0x1a,0x71,0x1d,0x29,0xc5,0x89,0x6f,0xb7,0x62,0x0e,0xaa,0x18,0xbe,0x1b,
    0xfc,0x56,0x3e,0x4b,0xc6,0xd2,0x79,0x20,0x9a,0xdb,0xc0,0xfe,0x78,0xcd,0x5a,0xf4,
    0x1f,0xdd,0xa8,0x33,0x88,0x07,0xc7,0x31,0xb1,0x12,0x10,0x59,0x27,0x80,0xec,0x5f,
    0x60,0x51,0x7f,0xa9,0x19,0xb5,0x4a,0x0d,0x2d,0xe5,0x7a,0x9f,0x93,0xc9,0x9c,0xef,
    0xa0,0xe0,0x3b,0x4d,0xae,0x2a,0xf5,0xb0,0xc8,0xeb,0xbb,0x3c,0x83,0x53,0x99,0x61,
    0x17,0x2b,0x04,0x7e,0xba,0x77,0xd6,0x26,0xe1,0x69,0x14,0x63,0x55,0x21,0x0c,0x7d
};

static const uint8_t kRcon[11] = {
    0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36
};

inline uint8_t xtime(uint8_t x) {
    return static_cast<uint8_t>((x << 1) ^ ((x & 0x80) ? 0x1b : 0x00));
}

inline uint8_t gmul(uint8_t a, uint8_t b) {
    uint8_t p = 0;
    for (int i = 0; i < 8; ++i) {
        if (b & 1) p ^= a;
        a = xtime(a);
        b >>= 1;
    }
    return p;
}

void ExpandAes256Key(const uint8_t key[32], uint8_t roundKeys[240]) {
    std::memcpy(roundKeys, key, 32);
    int bytesGenerated = 32;
    int rconIter = 1;
    uint8_t temp[4];
    while (bytesGenerated < 240) {
        std::memcpy(temp, roundKeys + bytesGenerated - 4, 4);
        if (bytesGenerated % 32 == 0) {
            uint8_t t = temp[0];
            temp[0] = kSBox[temp[1]] ^ kRcon[rconIter++];
            temp[1] = kSBox[temp[2]];
            temp[2] = kSBox[temp[3]];
            temp[3] = kSBox[t];
        } else if (bytesGenerated % 32 == 16) {
            for (int i = 0; i < 4; ++i) temp[i] = kSBox[temp[i]];
        }
        for (int i = 0; i < 4; ++i) {
            roundKeys[bytesGenerated] = roundKeys[bytesGenerated - 32] ^ temp[i];
            bytesGenerated++;
        }
    }
}

void AddRoundKey(uint8_t state[16], const uint8_t* rk) {
    for (int i = 0; i < 16; ++i) state[i] ^= rk[i];
}

void Aes256EncryptBlock(const uint8_t in[16], uint8_t out[16], const uint8_t rk[240]) {
    uint8_t s[16];
    std::memcpy(s, in, 16);
    AddRoundKey(s, rk);

    for (int round = 1; round <= 14; ++round) {
        for (int i = 0; i < 16; ++i) s[i] = kSBox[s[i]];
        // ShiftRows
        uint8_t t = s[1]; s[1] = s[5]; s[5] = s[9]; s[9] = s[13]; s[13] = t;
        std::swap(s[2], s[10]); std::swap(s[6], s[14]);
        t = s[15]; s[15] = s[11]; s[11] = s[7]; s[7] = s[3]; s[3] = t;

        if (round < 14) {
            for (int c = 0; c < 4; ++c) {
                int i = c * 4;
                uint8_t a0 = s[i], a1 = s[i+1], a2 = s[i+2], a3 = s[i+3];
                s[i]   = gmul(a0, 2) ^ gmul(a1, 3) ^ a2 ^ a3;
                s[i+1] = a0 ^ gmul(a1, 2) ^ gmul(a2, 3) ^ a3;
                s[i+2] = a0 ^ a1 ^ gmul(a2, 2) ^ gmul(a3, 3);
                s[i+3] = gmul(a0, 3) ^ a1 ^ a2 ^ gmul(a3, 2);
            }
        }
        AddRoundKey(s, rk + round * 16);
    }
    std::memcpy(out, s, 16);
}

void Aes256DecryptBlock(const uint8_t in[16], uint8_t out[16], const uint8_t rk[240]) {
    uint8_t s[16];
    std::memcpy(s, in, 16);
    AddRoundKey(s, rk + 14 * 16);

    for (int round = 13; round >= 0; --round) {
        // InvShiftRows
        uint8_t t = s[13]; s[13] = s[9]; s[9] = s[5]; s[5] = s[1]; s[1] = t;
        std::swap(s[2], s[10]); std::swap(s[6], s[14]);
        t = s[3]; s[3] = s[7]; s[7] = s[11]; s[11] = s[15]; s[15] = t;

        for (int i = 0; i < 16; ++i) s[i] = kInvSBox[s[i]];
        AddRoundKey(s, rk + round * 16);

        if (round > 0) {
            for (int c = 0; c < 4; ++c) {
                int i = c * 4;
                uint8_t a0 = s[i], a1 = s[i+1], a2 = s[i+2], a3 = s[i+3];
                s[i]   = gmul(a0, 14) ^ gmul(a1, 11) ^ gmul(a2, 13) ^ gmul(a3, 9);
                s[i+1] = gmul(a0, 9)  ^ gmul(a1, 14) ^ gmul(a2, 11) ^ gmul(a3, 13);
                s[i+2] = gmul(a0, 13) ^ gmul(a1, 9)  ^ gmul(a2, 14) ^ gmul(a3, 11);
                s[i+3] = gmul(a0, 11) ^ gmul(a1, 13) ^ gmul(a2, 9)  ^ gmul(a3, 14);
            }
        }
    }
    std::memcpy(out, s, 16);
}

inline uint32_t ReadLE32(const uint8_t* p) {
    return static_cast<uint32_t>(p[0]) |
           (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) |
           (static_cast<uint32_t>(p[3]) << 24);
}

inline uint16_t ReadLE16(const uint8_t* p) {
    return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

inline uint32_t Rol32(uint32_t v, int bits) {
    return (v << bits) | (v >> (32 - bits));
}

} // namespace

// Steam Symmetric Decryption:
// First 16 bytes = AES-256-ECB encrypted IV; remaining bytes = AES-256-CBC ciphertext with PKCS#7 padding
std::vector<uint8_t> SteamCrypto::DecryptSteamSymmetric(
    const uint8_t* input,
    size_t inputLen,
    const uint8_t* key32,
    size_t keyLen
) {
    if (keyLen != 32 || inputLen < 32 || (inputLen % 16) != 0) {
        return {};
    }
    uint8_t roundKeys[240];
    ExpandAes256Key(key32, roundKeys);

    uint8_t iv[16];
    Aes256DecryptBlock(input, iv, roundKeys);

    size_t cipherLen = inputLen - 16;
    std::vector<uint8_t> plain(cipherLen);
    uint8_t prevBlock[16];
    std::memcpy(prevBlock, iv, 16);

    for (size_t off = 0; off < cipherLen; off += 16) {
        const uint8_t* cipherBlock = input + 16 + off;
        uint8_t decBlock[16];
        Aes256DecryptBlock(cipherBlock, decBlock, roundKeys);
        for (int i = 0; i < 16; ++i) {
            plain[off + i] = decBlock[i] ^ prevBlock[i];
        }
        std::memcpy(prevBlock, cipherBlock, 16);
    }

    // Validate and remove PKCS#7 padding
    uint8_t pad = plain.back();
    if (pad >= 1 && pad <= 16 && pad <= plain.size()) {
        bool validPad = true;
        for (size_t i = plain.size() - pad; i < plain.size(); ++i) {
            if (plain[i] != pad) {
                validPad = false;
                break;
            }
        }
        if (validPad) {
            plain.resize(plain.size() - pad);
        }
    }
    return plain;
}

std::vector<uint8_t> SteamCrypto::EncryptSteamSymmetricForTest(
    const uint8_t* plain,
    size_t plainLen,
    const uint8_t* key32,
    const uint8_t* iv16
) {
    uint8_t roundKeys[240];
    ExpandAes256Key(key32, roundKeys);

    uint8_t encIv[16];
    Aes256EncryptBlock(iv16, encIv, roundKeys);

    size_t pad = 16 - (plainLen % 16);
    std::vector<uint8_t> padded(plainLen + pad);
    std::memcpy(padded.data(), plain, plainLen);
    std::memset(padded.data() + plainLen, static_cast<int>(pad), pad);

    std::vector<uint8_t> out(16 + padded.size());
    std::memcpy(out.data(), encIv, 16);

    uint8_t prev[16];
    std::memcpy(prev, iv16, 16);
    for (size_t off = 0; off < padded.size(); off += 16) {
        uint8_t xored[16];
        for (int i = 0; i < 16; ++i) xored[i] = padded[off + i] ^ prev[i];
        Aes256EncryptBlock(xored, out.data() + 16 + off, roundKeys);
        std::memcpy(prev, out.data() + 16 + off, 16);
    }
    return out;
}

std::vector<uint8_t> SteamCrypto::DecompressZlibOrGzip(const uint8_t* input, size_t inputLen) {
    if (inputLen == 0) return {};
    z_stream strm{};
    // 15 + 32 enables automatic zlib & gzip header detection
    if (inflateInit2(&strm, 15 + 32) != Z_OK) {
        return {};
    }
    strm.next_in = const_cast<Bytef*>(input);
    strm.avail_in = static_cast<uInt>(inputLen);

    std::vector<uint8_t> out;
    uint8_t buffer[16384];
    int ret = Z_OK;
    while (ret == Z_OK) {
        strm.next_out = buffer;
        strm.avail_out = sizeof(buffer);
        ret = inflate(&strm, Z_NO_FLUSH);
        size_t produced = sizeof(buffer) - strm.avail_out;
        if (produced > 0) {
            out.insert(out.end(), buffer, buffer + produced);
        }
    }
    inflateEnd(&strm);
    if (ret != Z_STREAM_END && out.empty()) {
        // Fallback: try raw deflate (-15)
        z_stream raw{};
        if (inflateInit2(&raw, -15) == Z_OK) {
            raw.next_in = const_cast<Bytef*>(input);
            raw.avail_in = static_cast<uInt>(inputLen);
            int r = Z_OK;
            while (r == Z_OK) {
                raw.next_out = buffer;
                raw.avail_out = sizeof(buffer);
                r = inflate(&raw, Z_NO_FLUSH);
                size_t produced = sizeof(buffer) - raw.avail_out;
                if (produced > 0) {
                    out.insert(out.end(), buffer, buffer + produced);
                }
            }
            inflateEnd(&raw);
        }
    }
    return out;
}

std::vector<uint8_t> SteamCrypto::UnpackSteamManifestZip(const uint8_t* input, size_t inputLen) {
    if (inputLen < 4) return {};
    // Already raw Steam manifest (magic 0x71F617D0)
    if (ReadLE32(input) == 0x71F617D0u) {
        return std::vector<uint8_t>(input, input + inputLen);
    }
    // ZIP Local File Header magic: PK\x03\x04
    if (inputLen >= 30 && input[0] == 'P' && input[1] == 'K' && input[2] == 0x03 && input[3] == 0x04) {
        uint16_t method = ReadLE16(input + 8);
        uint32_t compSize = ReadLE32(input + 18);
        uint16_t nameLen = ReadLE16(input + 26);
        uint16_t extraLen = ReadLE16(input + 28);
        size_t dataOffset = 30u + nameLen + extraLen;
        if (dataOffset >= inputLen) return {};
        size_t avail = (compSize > 0 && dataOffset + compSize <= inputLen)
                           ? compSize
                           : (inputLen - dataOffset);
        if (method == 0) {
            return std::vector<uint8_t>(input + dataOffset, input + dataOffset + avail);
        } else if (method == 8) {
            z_stream strm{};
            if (inflateInit2(&strm, -15) != Z_OK) return {};
            strm.next_in = const_cast<Bytef*>(input + dataOffset);
            strm.avail_in = static_cast<uInt>(avail);
            std::vector<uint8_t> out;
            uint8_t buf[16384];
            int ret = Z_OK;
            while (ret == Z_OK) {
                strm.next_out = buf;
                strm.avail_out = sizeof(buf);
                ret = inflate(&strm, Z_NO_FLUSH);
                size_t got = sizeof(buf) - strm.avail_out;
                if (got > 0) out.insert(out.end(), buf, buf + got);
            }
            inflateEnd(&strm);
            return out;
        }
    }
    return std::vector<uint8_t>(input, input + inputLen);
}

std::vector<uint8_t> SteamCrypto::DecompressLzmaRaw(
    const uint8_t props[5],
    const uint8_t* compressed,
    size_t compressedLen,
    size_t expectedOutSize
) {
    if (compressedLen < 5 || expectedOutSize == 0 || expectedOutSize > (256u * 1024u * 1024u)) {
        return {};
    }
    uint8_t propByte = props[0];
    if (propByte >= 225) {
        return {};
    }
    unsigned int lc = propByte % 9;
    propByte /= 9;
    unsigned int lp = propByte % 5;
    unsigned int pb = propByte / 5;
    uint32_t dictSize = ReadLE32(props + 1);
    if (dictSize < 4096) dictSize = 4096;

    constexpr uint32_t kNumBitModelTotalBits = 11;
    constexpr uint32_t kBitModelTotal = 1u << kNumBitModelTotalBits;
    constexpr uint32_t kNumMoveBits = 5;
    constexpr uint32_t kNumPosBitsMax = 4;
    constexpr uint32_t kNumStates = 12;
    constexpr uint32_t kNumLenToPosStates = 4;
    constexpr uint32_t kEndPosModelIndex = 14;
    constexpr uint32_t kNumFullDistances = 1u << (kEndPosModelIndex >> 1);
    constexpr uint32_t kNumAlignBits = 4;

    uint32_t range = 0xFFFFFFFFu;
    uint32_t code = 0;
    size_t inPos = 0;
    if (compressed[0] != 0) {
        return {};
    }
    inPos = 1;
    for (int i = 0; i < 4; ++i) {
        code = (code << 8) | (inPos < compressedLen ? compressed[inPos++] : 0);
    }

    auto normalize = [&]() {
        if (range < 0x01000000u) {
            range <<= 8;
            code = (code << 8) | (inPos < compressedLen ? compressed[inPos++] : 0);
        }
    };

    auto decodeBit = [&](uint16_t& prob) -> uint32_t {
        uint32_t bound = (range >> kNumBitModelTotalBits) * prob;
        if (code < bound) {
            range = bound;
            prob = static_cast<uint16_t>(prob + ((kBitModelTotal - prob) >> kNumMoveBits));
            normalize();
            return 0;
        } else {
            range -= bound;
            code -= bound;
            prob = static_cast<uint16_t>(prob - (prob >> kNumMoveBits));
            normalize();
            return 1;
        }
    };

    auto decodeBitTree = [&](uint16_t* probs, int numBits) -> uint32_t {
        uint32_t m = 1;
        for (int i = 0; i < numBits; ++i) {
            m = (m << 1) | decodeBit(probs[m]);
        }
        return m - (1u << numBits);
    };

    auto decodeBitTreeReverse = [&](uint16_t* probs, int numBits) -> uint32_t {
        uint32_t m = 1;
        uint32_t sym = 0;
        for (int i = 0; i < numBits; ++i) {
            uint32_t bit = decodeBit(probs[m]);
            m = (m << 1) | bit;
            sym |= (bit << i);
        }
        return sym;
    };

    auto decodeDirectBits = [&](int numBits) -> uint32_t {
        uint32_t res = 0;
        for (int i = 0; i < numBits; ++i) {
            range >>= 1;
            code -= range;
            uint32_t t = 0u - (code >> 31);
            code += range & t;
            res = (res << 1) | (1u - (t & 1u));
            normalize();
        }
        return res;
    };

    struct LenDecoder {
        uint16_t choice = 1024;
        uint16_t choice2 = 1024;
        uint16_t low[1u << kNumPosBitsMax][8];
        uint16_t mid[1u << kNumPosBitsMax][8];
        uint16_t high[256];
        LenDecoder() {
            for (auto& row : low) for (auto& v : row) v = 1024;
            for (auto& row : mid) for (auto& v : row) v = 1024;
            for (auto& v : high) v = 1024;
        }
    };

    auto decodeLen = [&](LenDecoder& ld, uint32_t posState) -> uint32_t {
        if (decodeBit(ld.choice) == 0) {
            return decodeBitTree(ld.low[posState], 3);
        }
        if (decodeBit(ld.choice2) == 0) {
            return 8u + decodeBitTree(ld.mid[posState], 3);
        }
        return 16u + decodeBitTree(ld.high, 8);
    };

    std::vector<uint16_t> isMatch(kNumStates << kNumPosBitsMax, 1024);
    std::vector<uint16_t> isRep(kNumStates, 1024);
    std::vector<uint16_t> isRepG0(kNumStates, 1024);
    std::vector<uint16_t> isRepG1(kNumStates, 1024);
    std::vector<uint16_t> isRepG2(kNumStates, 1024);
    std::vector<uint16_t> isRep0Long(kNumStates << kNumPosBitsMax, 1024);
    std::vector<uint16_t> posSlot(kNumLenToPosStates * 64, 1024);
    std::vector<uint16_t> posDecoders(kNumFullDistances - kEndPosModelIndex + 1, 1024);
    uint16_t alignDec[1u << kNumAlignBits];
    for (auto& v : alignDec) v = 1024;

    uint32_t numLitProbs = 0x300u << (lc + lp);
    std::vector<uint16_t> litProbs(numLitProbs, 1024);
    LenDecoder lenDec;
    LenDecoder repLenDec;

    std::vector<uint8_t> out;
    out.reserve(expectedOutSize);

    uint32_t state = 0;
    uint32_t rep0 = 0, rep1 = 0, rep2 = 0, rep3 = 0;
    uint32_t posMask = (1u << pb) - 1u;
    uint32_t lpMask = (1u << lp) - 1u;

    while (out.size() < expectedOutSize) {
        uint32_t posState = static_cast<uint32_t>(out.size()) & posMask;
        if (decodeBit(isMatch[(state << kNumPosBitsMax) + posState]) == 0) {
            uint8_t prevByte = out.empty() ? 0 : out.back();
            uint32_t litState = ((static_cast<uint32_t>(out.size()) & lpMask) << lc) + (prevByte >> (8 - lc));
            uint16_t* probs = litProbs.data() + litState * 0x300u;
            uint32_t sym = 1;
            if (state >= 7) {
                uint8_t matchByte = (rep0 < out.size()) ? out[out.size() - 1 - rep0] : 0;
                do {
                    uint32_t matchBit = (matchByte >> 7) & 1u;
                    matchByte <<= 1;
                    uint32_t bit = decodeBit(probs[((1u + matchBit) << 8) + sym]);
                    sym = (sym << 1) | bit;
                    if (matchBit != bit) {
                        while (sym < 0x100u) sym = (sym << 1) | decodeBit(probs[sym]);
                        break;
                    }
                } while (sym < 0x100u);
            } else {
                while (sym < 0x100u) sym = (sym << 1) | decodeBit(probs[sym]);
            }
            out.push_back(static_cast<uint8_t>(sym - 0x100u));
            state = (state < 4) ? 0 : (state < 10 ? state - 3 : state - 6);
        } else {
            uint32_t len = 0;
            if (decodeBit(isRep[state]) == 1) {
                if (decodeBit(isRepG0[state]) == 0) {
                    if (decodeBit(isRep0Long[(state << kNumPosBitsMax) + posState]) == 0) {
                        state = state < 7 ? 9 : 11;
                        if (rep0 >= out.size()) return {};
                        out.push_back(out[out.size() - 1 - rep0]);
                        continue;
                    }
                } else {
                    uint32_t dist = 0;
                    if (decodeBit(isRepG1[state]) == 0) {
                        dist = rep1;
                    } else {
                        if (decodeBit(isRepG2[state]) == 0) {
                            dist = rep2;
                        } else {
                            dist = rep3;
                            rep3 = rep2;
                        }
                        rep2 = rep1;
                    }
                    rep1 = rep0;
                    rep0 = dist;
                }
                len = decodeLen(repLenDec, posState) + 2;
                state = state < 7 ? 8 : 11;
            } else {
                rep3 = rep2;
                rep2 = rep1;
                rep1 = rep0;
                len = decodeLen(lenDec, posState) + 2;
                state = state < 7 ? 7 : 10;
                uint32_t lenState = (len - 2 < kNumLenToPosStates) ? (len - 2) : (kNumLenToPosStates - 1);
                uint32_t slot = decodeBitTree(posSlot.data() + lenState * 64, 6);
                if (slot >= 4) {
                    int numDirectBits = static_cast<int>((slot >> 1) - 1);
                    rep0 = (2u | (slot & 1u)) << numDirectBits;
                    if (slot < kEndPosModelIndex) {
                        rep0 += decodeBitTreeReverse(posDecoders.data() + rep0 - slot - 1, numDirectBits);
                    } else {
                        rep0 += decodeDirectBits(numDirectBits - kNumAlignBits) << kNumAlignBits;
                        rep0 += decodeBitTreeReverse(alignDec, kNumAlignBits);
                    }
                } else {
                    rep0 = slot;
                }
                if (rep0 == 0xFFFFFFFFu) {
                    break; // End-of-stream marker
                }
            }
            if (rep0 >= out.size() || rep0 >= dictSize) {
                return {};
            }
            for (uint32_t k = 0; k < len && out.size() < expectedOutSize; ++k) {
                out.push_back(out[out.size() - 1 - rep0]);
            }
        }
    }
    return out;
}

// Steam VZip ("VZ") format:
// 7-byte header ('V','Z',ver,crc/ts[4]) + 5-byte LZMA props + LZMA stream + 10-byte footer (crc32[4], size[4], 'v','Z')
std::vector<uint8_t> SteamCrypto::UnpackSteamVZip(const uint8_t* input, size_t inputLen) {
    if (inputLen < 22 || input[0] != 'V' || input[1] != 'Z') {
        return {};
    }
    if (input[inputLen - 2] != 'v' || input[inputLen - 1] != 'Z') {
        return {};
    }
    uint32_t expectedSize = ReadLE32(input + inputLen - 6);
    const uint8_t* props = input + 7;
    const uint8_t* comp = input + 12;
    size_t compLen = inputLen - 22;
    return DecompressLzmaRaw(props, comp, compLen, expectedSize);
}

// Steam VZstd ("VSZa") format (modern Steam3 CDN chunks):
// 8-byte header ('V','S','Z','a', crc32[4]) + Zstd frame + 15-byte footer (crc32[4], outSize[4], 0[4], 'z','S','V')
std::vector<uint8_t> SteamCrypto::UnpackSteamVZstd(
    const uint8_t* input,
    size_t inputLen,
    uint32_t expectedOutSize
) {
    if (input == nullptr || inputLen < 8) {
        return {};
    }
    const uint8_t* framePtr = input;
    size_t frameLen = inputLen;
    size_t outSize = expectedOutSize;

    // Valve VSZa envelope
    if (inputLen >= 23 &&
        input[0] == 'V' && input[1] == 'S' && input[2] == 'Z' && input[3] == 'a' &&
        input[inputLen - 3] == 'z' && input[inputLen - 2] == 'S' && input[inputLen - 1] == 'V') {
        uint32_t footerSize = ReadLE32(input + inputLen - 11);
        if (footerSize > 0 && footerSize <= (128u * 1024u * 1024u)) {
            outSize = footerSize;
        }
        framePtr = input + 8;
        frameLen = inputLen - 23;
    }

    unsigned long long contentSize = ZSTD_getFrameContentSize(framePtr, frameLen);
    if (contentSize != ZSTD_CONTENTSIZE_UNKNOWN && contentSize != ZSTD_CONTENTSIZE_ERROR && contentSize <= (128ULL * 1024ULL * 1024ULL)) {
        outSize = static_cast<size_t>(contentSize);
    }
    if (outSize == 0 || outSize > (128u * 1024u * 1024u)) {
        return {};
    }

    std::vector<uint8_t> out(outSize);
    size_t res = ZSTD_decompress(out.data(), out.size(), framePtr, frameLen);
    if (ZSTD_isError(res)) {
        return {};
    }
    out.resize(res);
    return out;
}

std::vector<uint8_t> SteamCrypto::DecryptAndDecompressChunk(
    const uint8_t* encrypted,
    size_t encryptedLen,
    const uint8_t* key32,
    size_t keyLen,
    uint32_t expectedUncompressedSize
) {
    auto decrypted = DecryptSteamSymmetric(encrypted, encryptedLen, key32, keyLen);
    if (decrypted.empty()) {
        return {};
    }
    // Check Valve VZstd ("VSZa") or raw Zstd frame (0x28 0xB5 0x2F 0xFD) — used by modern Steam3 depots!
    if ((decrypted.size() >= 23 && decrypted[0] == 'V' && decrypted[1] == 'S' &&
         decrypted[2] == 'Z' && decrypted[3] == 'a') ||
        (decrypted.size() >= 4 && decrypted[0] == 0x28 && decrypted[1] == 0xB5 &&
         decrypted[2] == 0x2F && decrypted[3] == 0xFD)) {
        auto zstdOut = UnpackSteamVZstd(decrypted.data(), decrypted.size(), expectedUncompressedSize);
        if (!zstdOut.empty()) {
            return zstdOut;
        }
    }
    // Check Valve VZip ("VZ") LZMA container (used heavily by classic & modern Steam Galgames)
    if (decrypted.size() >= 22 && decrypted[0] == 'V' && decrypted[1] == 'Z' &&
        decrypted[decrypted.size() - 2] == 'v' && decrypted[decrypted.size() - 1] == 'Z') {
        auto lzmaOut = UnpackSteamVZip(decrypted.data(), decrypted.size());
        if (!lzmaOut.empty()) {
            return lzmaOut;
        }
    }
    // Check ZIP container ("PK\x03\x04")
    if (decrypted.size() >= 30 && decrypted[0] == 'P' && decrypted[1] == 'K' &&
        decrypted[2] == 0x03 && decrypted[3] == 0x04) {
        return UnpackSteamManifestZip(decrypted.data(), decrypted.size());
    }
    // Check zlib/gzip header
    if (decrypted.size() >= 2 &&
        ((decrypted[0] == 0x78 && (decrypted[1] == 0x01 || decrypted[1] == 0x9C || decrypted[1] == 0xDA)) ||
         (decrypted[0] == 0x1F && decrypted[1] == 0x8B))) {
        auto inflated = DecompressZlibOrGzip(decrypted.data(), decrypted.size());
        if (!inflated.empty()) {
            return inflated;
        }
    }
    // Raw uncompressed chunk
    if (expectedUncompressedSize > 0 && decrypted.size() >= expectedUncompressedSize) {
        decrypted.resize(expectedUncompressedSize);
    }
    return decrypted;
}

std::string SteamCrypto::Sha1Hex(const uint8_t* data, size_t len) {
    uint32_t h0 = 0x67452301u;
    uint32_t h1 = 0xEFCDAB89u;
    uint32_t h2 = 0x98BADCFEu;
    uint32_t h3 = 0x10325476u;
    uint32_t h4 = 0xC3D2E1F0u;

    uint64_t bitLen = static_cast<uint64_t>(len) * 8ULL;
    std::vector<uint8_t> msg(data, data + len);
    msg.push_back(0x80);
    while ((msg.size() % 64) != 56) msg.push_back(0x00);
    for (int i = 7; i >= 0; --i) {
        msg.push_back(static_cast<uint8_t>((bitLen >> (i * 8)) & 0xFF));
    }

    uint32_t w[80];
    for (size_t chunk = 0; chunk < msg.size(); chunk += 64) {
        for (int i = 0; i < 16; ++i) {
            w[i] = (static_cast<uint32_t>(msg[chunk + i*4]) << 24) |
                   (static_cast<uint32_t>(msg[chunk + i*4 + 1]) << 16) |
                   (static_cast<uint32_t>(msg[chunk + i*4 + 2]) << 8) |
                   (static_cast<uint32_t>(msg[chunk + i*4 + 3]));
        }
        for (int i = 16; i < 80; ++i) {
            w[i] = Rol32(w[i-3] ^ w[i-8] ^ w[i-14] ^ w[i-16], 1);
        }
        uint32_t a = h0, b = h1, c = h2, d = h3, e = h4;
        for (int i = 0; i < 80; ++i) {
            uint32_t f, k;
            if (i < 20) { f = (b & c) | ((~b) & d); k = 0x5A827999u; }
            else if (i < 40) { f = b ^ c ^ d; k = 0x6ED9EBA1u; }
            else if (i < 60) { f = (b & c) | (b & d) | (c & d); k = 0x8F1BBCDCu; }
            else { f = b ^ c ^ d; k = 0xCA62C1D6u; }
            uint32_t temp = Rol32(a, 5) + f + e + k + w[i];
            e = d; d = c; c = Rol32(b, 30); b = a; a = temp;
        }
        h0 += a; h1 += b; h2 += c; h3 += d; h4 += e;
    }

    std::ostringstream oss;
    oss << std::hex << std::setfill('0')
        << std::setw(8) << h0 << std::setw(8) << h1
        << std::setw(8) << h2 << std::setw(8) << h3 << std::setw(8) << h4;
    return oss.str();
}

uint32_t SteamCrypto::Adler32(const uint8_t* data, size_t len) {
    return static_cast<uint32_t>(adler32(1L, data, static_cast<uInt>(len)));
}

// Steam's 0-seeded Adler32 (exact O(1) conversion from RFC 1950 seed=1, matching SteamKit2/FastChunkCrypto)
uint32_t SteamCrypto::SteamAdler32(const uint8_t* data, size_t len) {
    if (data == nullptr || len == 0) return 0;
    constexpr uint64_t kBase = 65521ULL;
    uint64_t rfc = static_cast<uint64_t>(adler32(1L, data, static_cast<uInt>(len)));
    uint64_t s1Rfc = rfc & 0xFFFFULL;
    uint64_t s2Rfc = (rfc >> 16) & 0xFFFFULL;
    uint64_t s1 = (s1Rfc + kBase - 1ULL) % kBase;
    uint64_t s2 = (s2Rfc + kBase - (static_cast<uint64_t>(len) % kBase)) % kBase;
    return static_cast<uint32_t>((s2 << 16) | s1);
}

} // namespace harmonygal
