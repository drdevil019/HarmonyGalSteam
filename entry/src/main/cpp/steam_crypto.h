#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace harmonygal {

// Self-contained FIPS-197 AES-256 (ECB single-block + Steam symmetric CBC with encrypted 16-byte IV)
// Zero external OpenSSL ABI dependency across HarmonyOS 5.0 / 6.0 / 7.0 NDK toolchains.
class SteamCrypto {
public:
    static std::vector<uint8_t> DecryptSteamSymmetric(
        const uint8_t* input,
        size_t inputLen,
        const uint8_t* key32,
        size_t keyLen
    );

    static std::vector<uint8_t> EncryptSteamSymmetricForTest(
        const uint8_t* plain,
        size_t plainLen,
        const uint8_t* key32,
        const uint8_t* iv16
    );

    static std::vector<uint8_t> DecompressZlibOrGzip(const uint8_t* input, size_t inputLen);

    static std::vector<uint8_t> DecompressLzmaRaw(
        const uint8_t props[5],
        const uint8_t* compressed,
        size_t compressedLen,
        size_t expectedOutSize
    );

    static std::vector<uint8_t> UnpackSteamVZip(const uint8_t* input, size_t inputLen);

    static std::vector<uint8_t> UnpackSteamVZstd(
        const uint8_t* input,
        size_t inputLen,
        uint32_t expectedOutSize
    );

    static std::vector<uint8_t> UnpackSteamManifestZip(const uint8_t* input, size_t inputLen);

    static std::vector<uint8_t> DecryptAndDecompressChunk(
        const uint8_t* encrypted,
        size_t encryptedLen,
        const uint8_t* key32,
        size_t keyLen,
        uint32_t expectedUncompressedSize
    );

    static std::string Sha1Hex(const uint8_t* data, size_t len);
    static uint32_t Adler32(const uint8_t* data, size_t len);
    static uint32_t SteamAdler32(const uint8_t* data, size_t len);
};

} // namespace harmonygal
