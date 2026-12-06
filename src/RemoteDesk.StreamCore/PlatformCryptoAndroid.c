#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/random.h>
#include <unistd.h>

#include "Limelight-internal.h"

struct evp_cipher_ctx_st {
    int currentAlgorithm;
    int keyLength;
    uint8_t key[32];
    uint32_t roundKeys[60];
    int nr;
    bool keyScheduleReady;

    // Cached GHASH subkey H = AES_K(0^128) for AES-GCM
    uint64_t ghashHHi;
    uint64_t ghashHLo;
    bool gcmReady;

    // Stateful AES-CBC state
    uint8_t cbcIv[16];
    uint8_t cbcPending[16];
    int cbcPendingLen;
    bool cbcActive;
    bool cbcIsEncrypt;
};

static const uint8_t AES_SBOX[256] = {
    0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
    0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
    0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
    0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
    0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
    0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
    0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
    0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
    0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
    0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
    0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
    0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
    0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
    0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
    0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
    0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16
};

static const uint8_t AES_INV_SBOX[256] = {
    0x52, 0x09, 0x6a, 0xd5, 0x30, 0x36, 0xa5, 0x38, 0xbf, 0x40, 0xa3, 0x9e, 0x81, 0xf3, 0xd7, 0xfb,
    0x7c, 0xe3, 0x39, 0x82, 0x9b, 0x2f, 0xff, 0x87, 0x34, 0x8e, 0x43, 0x44, 0xc4, 0xde, 0xe9, 0xcb,
    0x54, 0x7b, 0x94, 0x32, 0xa6, 0xc2, 0x23, 0x3d, 0xee, 0x4c, 0x95, 0x0b, 0x42, 0xfa, 0xc3, 0x4e,
    0x08, 0x2e, 0xa1, 0x66, 0x28, 0xd9, 0x24, 0xb2, 0x76, 0x5b, 0xa2, 0x49, 0x6d, 0x8b, 0xd1, 0x25,
    0x72, 0xf8, 0xf6, 0x64, 0x86, 0x68, 0x98, 0x16, 0xd4, 0xa4, 0x5c, 0xcc, 0x5d, 0x65, 0xb6, 0x92,
    0x6c, 0x70, 0x48, 0x50, 0xfd, 0xed, 0xb9, 0xda, 0x5e, 0x15, 0x46, 0x57, 0xa7, 0x8d, 0x9d, 0x84,
    0x90, 0xd8, 0xab, 0x00, 0x8c, 0xbc, 0xd3, 0x0a, 0xf7, 0xe4, 0x58, 0x05, 0xb8, 0xb3, 0x45, 0x06,
    0xd0, 0x2c, 0x1e, 0x8f, 0xca, 0x3f, 0x0f, 0x02, 0xc1, 0xaf, 0xbd, 0x03, 0x01, 0x13, 0x8a, 0x6b,
    0x3a, 0x91, 0x11, 0x41, 0x4f, 0x67, 0xdc, 0xea, 0x97, 0xf2, 0xcf, 0xce, 0xf0, 0xb4, 0xe6, 0x73,
    0x96, 0xac, 0x74, 0x22, 0xe7, 0xad, 0x35, 0x85, 0xe2, 0xf9, 0x37, 0xe8, 0x1c, 0x75, 0xdf, 0x6e,
    0x47, 0xf1, 0x1a, 0x71, 0x1d, 0x29, 0xc5, 0x89, 0x6f, 0xb7, 0x62, 0x0e, 0xaa, 0x18, 0xbe, 0x1b,
    0xfc, 0x56, 0x3e, 0x4b, 0xc6, 0xd2, 0x79, 0x20, 0x9a, 0xdb, 0xc0, 0xfe, 0x78, 0xcd, 0x5a, 0xf4,
    0x1f, 0xdd, 0xa8, 0x33, 0x88, 0x07, 0xc7, 0x31, 0xb1, 0x12, 0x10, 0x59, 0x27, 0x80, 0xec, 0x5f,
    0x60, 0x51, 0x7f, 0xa9, 0x19, 0xb5, 0x4a, 0x0d, 0x2d, 0xe5, 0x7a, 0x9f, 0x93, 0xc9, 0x9c, 0xef,
    0xa0, 0xe0, 0x3b, 0x4d, 0xae, 0x2a, 0xf5, 0xb0, 0xc8, 0xeb, 0xbb, 0x3c, 0x83, 0x53, 0x99, 0x61,
    0x17, 0x2b, 0x04, 0x7e, 0xba, 0x77, 0xd6, 0x26, 0xe1, 0x69, 0x14, 0x63, 0x55, 0x21, 0x0c, 0x7d
};

static const uint8_t AES_RCON[11] = {
    0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36
};

static inline uint32_t loadBe32(const uint8_t* p) {
    return ((uint32_t)p[0] << 24) |
           ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8)  |
           ((uint32_t)p[3]);
}

static inline void storeBe32(uint8_t* p, uint32_t v) {
    p[0] = (uint8_t)(v >> 24);
    p[1] = (uint8_t)(v >> 16);
    p[2] = (uint8_t)(v >> 8);
    p[3] = (uint8_t)(v);
}

static inline uint64_t loadBe64(const uint8_t* p) {
    return ((uint64_t)p[0] << 56) |
           ((uint64_t)p[1] << 48) |
           ((uint64_t)p[2] << 40) |
           ((uint64_t)p[3] << 32) |
           ((uint64_t)p[4] << 24) |
           ((uint64_t)p[5] << 16) |
           ((uint64_t)p[6] << 8)  |
           ((uint64_t)p[7]);
}

static inline void storeBe64(uint8_t* p, uint64_t v) {
    p[0] = (uint8_t)(v >> 56);
    p[1] = (uint8_t)(v >> 48);
    p[2] = (uint8_t)(v >> 40);
    p[3] = (uint8_t)(v >> 32);
    p[4] = (uint8_t)(v >> 24);
    p[5] = (uint8_t)(v >> 16);
    p[6] = (uint8_t)(v >> 8);
    p[7] = (uint8_t)(v);
}

static inline uint8_t xtime(uint8_t x) {
    return (uint8_t)((x << 1) ^ (((x >> 7) & 1u) * 0x1bu));
}

static inline uint32_t subWord(uint32_t w) {
    return ((uint32_t)AES_SBOX[(w >> 24) & 0xffu] << 24) |
           ((uint32_t)AES_SBOX[(w >> 16) & 0xffu] << 16) |
           ((uint32_t)AES_SBOX[(w >> 8) & 0xffu] << 8)   |
           ((uint32_t)AES_SBOX[w & 0xffu]);
}

static inline uint32_t rotWord(uint32_t w) {
    return (w << 8) | (w >> 24);
}

static bool aesExpandKey(EVP_CIPHER_CTX* c, const uint8_t* key, int keyLength) {
    if (keyLength != 16 && keyLength != 24 && keyLength != 32) {
        return false;
    }

    if (c->keyScheduleReady && c->keyLength == keyLength && memcmp(c->key, key, (size_t)keyLength) == 0) {
        return true;
    }

    const int nk = keyLength / 4;
    const int nr = nk + 6;
    const int totalWords = 4 * (nr + 1);

    for (int i = 0; i < nk; ++i) {
        c->roundKeys[i] = loadBe32(key + i * 4);
    }

    for (int i = nk; i < totalWords; ++i) {
        uint32_t temp = c->roundKeys[i - 1];
        if (i % nk == 0) {
            temp = subWord(rotWord(temp)) ^ ((uint32_t)AES_RCON[i / nk] << 24);
        } else if (nk > 6 && (i % nk == 4)) {
            temp = subWord(temp);
        }
        c->roundKeys[i] = c->roundKeys[i - nk] ^ temp;
    }

    memcpy(c->key, key, (size_t)keyLength);
    c->keyLength = keyLength;
    c->nr = nr;
    c->keyScheduleReady = true;
    c->gcmReady = false;
    return true;
}

static void addRoundKey(uint8_t s[16], const uint32_t* rk) {
    for (int col = 0; col < 4; ++col) {
        uint32_t k = rk[col];
        s[col * 4 + 0] ^= (uint8_t)(k >> 24);
        s[col * 4 + 1] ^= (uint8_t)(k >> 16);
        s[col * 4 + 2] ^= (uint8_t)(k >> 8);
        s[col * 4 + 3] ^= (uint8_t)(k);
    }
}

static void aesEncryptBlock(const EVP_CIPHER_CTX* c, const uint8_t in[16], uint8_t out[16]) {
    uint8_t s[16];
    memcpy(s, in, 16);

    addRoundKey(s, c->roundKeys);

    for (int round = 1; round < c->nr; ++round) {
        for (int i = 0; i < 16; ++i) {
            s[i] = AES_SBOX[s[i]];
        }

        uint8_t t = s[1];
        s[1] = s[5];
        s[5] = s[9];
        s[9] = s[13];
        s[13] = t;

        t = s[2]; s[2] = s[10]; s[10] = t;
        t = s[6]; s[6] = s[14]; s[14] = t;

        t = s[15];
        s[15] = s[11];
        s[11] = s[7];
        s[7] = s[3];
        s[3] = t;

        for (int col = 0; col < 4; ++col) {
            uint8_t* p = s + col * 4;
            uint8_t a0 = p[0], a1 = p[1], a2 = p[2], a3 = p[3];
            uint8_t xo = (uint8_t)(a0 ^ a1 ^ a2 ^ a3);
            p[0] ^= xo ^ xtime((uint8_t)(a0 ^ a1));
            p[1] ^= xo ^ xtime((uint8_t)(a1 ^ a2));
            p[2] ^= xo ^ xtime((uint8_t)(a2 ^ a3));
            p[3] ^= xo ^ xtime((uint8_t)(a3 ^ a0));
        }

        addRoundKey(s, c->roundKeys + round * 4);
    }

    for (int i = 0; i < 16; ++i) {
        s[i] = AES_SBOX[s[i]];
    }

    uint8_t t = s[1];
    s[1] = s[5];
    s[5] = s[9];
    s[9] = s[13];
    s[13] = t;

    t = s[2]; s[2] = s[10]; s[10] = t;
    t = s[6]; s[6] = s[14]; s[14] = t;

    t = s[15];
    s[15] = s[11];
    s[11] = s[7];
    s[7] = s[3];
    s[3] = t;

    addRoundKey(s, c->roundKeys + c->nr * 4);
    memcpy(out, s, 16);
}

static void aesDecryptBlock(const EVP_CIPHER_CTX* c, const uint8_t in[16], uint8_t out[16]) {
    uint8_t s[16];
    memcpy(s, in, 16);

    addRoundKey(s, c->roundKeys + c->nr * 4);

    for (int round = c->nr - 1; round >= 1; --round) {
        uint8_t t = s[13];
        s[13] = s[9];
        s[9] = s[5];
        s[5] = s[1];
        s[1] = t;

        t = s[2]; s[2] = s[10]; s[10] = t;
        t = s[6]; s[6] = s[14]; s[14] = t;

        t = s[3];
        s[3] = s[7];
        s[7] = s[11];
        s[11] = s[15];
        s[15] = t;

        for (int i = 0; i < 16; ++i) {
            s[i] = AES_INV_SBOX[s[i]];
        }

        addRoundKey(s, c->roundKeys + round * 4);

        for (int col = 0; col < 4; ++col) {
            uint8_t* p = s + col * 4;
            uint8_t u = xtime(xtime((uint8_t)(p[0] ^ p[2])));
            uint8_t v = xtime(xtime((uint8_t)(p[1] ^ p[3])));
            p[0] ^= u;
            p[1] ^= v;
            p[2] ^= u;
            p[3] ^= v;

            uint8_t a0 = p[0], a1 = p[1], a2 = p[2], a3 = p[3];
            uint8_t xo = (uint8_t)(a0 ^ a1 ^ a2 ^ a3);
            p[0] ^= xo ^ xtime((uint8_t)(a0 ^ a1));
            p[1] ^= xo ^ xtime((uint8_t)(a1 ^ a2));
            p[2] ^= xo ^ xtime((uint8_t)(a2 ^ a3));
            p[3] ^= xo ^ xtime((uint8_t)(a3 ^ a0));
        }
    }

    uint8_t t = s[13];
    s[13] = s[9];
    s[9] = s[5];
    s[5] = s[1];
    s[1] = t;

    t = s[2]; s[2] = s[10]; s[10] = t;
    t = s[6]; s[6] = s[14]; s[14] = t;

    t = s[3];
    s[3] = s[7];
    s[7] = s[11];
    s[11] = s[15];
    s[15] = t;

    for (int i = 0; i < 16; ++i) {
        s[i] = AES_INV_SBOX[s[i]];
    }

    addRoundKey(s, c->roundKeys);
    memcpy(out, s, 16);
}

static inline void inc32(uint8_t counterBlock[16]) {
    uint32_t c = loadBe32(counterBlock + 12);
    c += 1u;
    storeBe32(counterBlock + 12, c);
}

// Constant-time multiplication in GF(2^128) per NIST SP 800-38D Algorithm 1.
static void gf128Mul(uint64_t* xHi, uint64_t* xLo, uint64_t yHi, uint64_t yLo) {
    uint64_t zHi = 0;
    uint64_t zLo = 0;
    uint64_t vHi = yHi;
    uint64_t vLo = yLo;
    const uint64_t aHi = *xHi;
    const uint64_t aLo = *xLo;

    for (int i = 0; i < 64; ++i) {
        uint64_t bit = (aHi >> (63 - i)) & 1ULL;
        uint64_t mask = (uint64_t)0 - bit;
        zHi ^= (vHi & mask);
        zLo ^= (vLo & mask);

        uint64_t lsb = vLo & 1ULL;
        uint64_t rmask = (uint64_t)0 - lsb;
        vLo = (vLo >> 1) | (vHi << 63);
        vHi >>= 1;
        vHi ^= (0xE100000000000000ULL & rmask);
    }

    for (int i = 0; i < 64; ++i) {
        uint64_t bit = (aLo >> (63 - i)) & 1ULL;
        uint64_t mask = (uint64_t)0 - bit;
        zHi ^= (vHi & mask);
        zLo ^= (vLo & mask);

        uint64_t lsb = vLo & 1ULL;
        uint64_t rmask = (uint64_t)0 - lsb;
        vLo = (vLo >> 1) | (vHi << 63);
        vHi >>= 1;
        vHi ^= (0xE100000000000000ULL & rmask);
    }

    *xHi = zHi;
    *xLo = zLo;
}

static void ghashUpdate(uint64_t* yHi, uint64_t* yLo, uint64_t hHi, uint64_t hLo,
                        const uint8_t* data, size_t len) {
    size_t offset = 0;
    while (offset + 16 <= len) {
        *yHi ^= loadBe64(data + offset);
        *yLo ^= loadBe64(data + offset + 8);
        gf128Mul(yHi, yLo, hHi, hLo);
        offset += 16;
    }

    if (offset < len) {
        uint8_t tail[16];
        memset(tail, 0, sizeof(tail));
        memcpy(tail, data + offset, len - offset);
        *yHi ^= loadBe64(tail);
        *yLo ^= loadBe64(tail + 8);
        gf128Mul(yHi, yLo, hHi, hLo);
    }
}

static bool ensureGcmKey(EVP_CIPHER_CTX* c, const unsigned char* key, int keyLength) {
    if (!aesExpandKey(c, key, keyLength)) {
        return false;
    }
    if (c->gcmReady) {
        return true;
    }

    uint8_t zeroBlock[16];
    uint8_t hBlock[16];
    memset(zeroBlock, 0, sizeof(zeroBlock));
    aesEncryptBlock(c, zeroBlock, hBlock);

    c->ghashHHi = loadBe64(hBlock);
    c->ghashHLo = loadBe64(hBlock + 8);
    c->gcmReady = true;
    c->currentAlgorithm = ALGORITHM_AES_GCM;
    return true;
}

static void gcmDeriveJ0(const EVP_CIPHER_CTX* c, const uint8_t* iv, size_t ivLen, uint8_t j0[16]) {
    if (ivLen == 12) {
        memcpy(j0, iv, 12);
        j0[12] = 0;
        j0[13] = 0;
        j0[14] = 0;
        j0[15] = 1;
        return;
    }

    uint64_t yHi = 0;
    uint64_t yLo = 0;
    ghashUpdate(&yHi, &yLo, c->ghashHHi, c->ghashHLo, iv, ivLen);

    uint8_t lenBlock[16];
    memset(lenBlock, 0, 8);
    storeBe64(lenBlock + 8, (uint64_t)ivLen * 8ULL);
    ghashUpdate(&yHi, &yLo, c->ghashHHi, c->ghashHLo, lenBlock, 16);

    storeBe64(j0, yHi);
    storeBe64(j0 + 8, yLo);
}

static void gcmGctr(const EVP_CIPHER_CTX* c, const uint8_t icb[16],
                    const uint8_t* input, uint8_t* output, size_t len) {
    if (len == 0) {
        return;
    }

    uint8_t cb[16];
    uint8_t keystream[16];
    memcpy(cb, icb, 16);

    size_t offset = 0;
    while (offset < len) {
        aesEncryptBlock(c, cb, keystream);
        inc32(cb);

        size_t chunk = len - offset;
        if (chunk > 16) {
            chunk = 16;
        }
        for (size_t i = 0; i < chunk; ++i) {
            output[offset + i] = input[offset + i] ^ keystream[i];
        }
        offset += chunk;
    }
}

static void gcmComputeTag(const EVP_CIPHER_CTX* c, const uint8_t j0[16],
                          const uint8_t* ciphertext, size_t ctLen, uint8_t tagOut[16]) {
    uint64_t yHi = 0;
    uint64_t yLo = 0;

    if (ctLen > 0) {
        ghashUpdate(&yHi, &yLo, c->ghashHHi, c->ghashHLo, ciphertext, ctLen);
    }

    uint8_t lenBlock[16];
    storeBe64(lenBlock, 0ULL);
    storeBe64(lenBlock + 8, (uint64_t)ctLen * 8ULL);
    ghashUpdate(&yHi, &yLo, c->ghashHHi, c->ghashHLo, lenBlock, 16);

    uint8_t sBlock[16];
    storeBe64(sBlock, yHi);
    storeBe64(sBlock + 8, yLo);

    uint8_t ekJ0[16];
    aesEncryptBlock(c, j0, ekJ0);

    for (int i = 0; i < 16; ++i) {
        tagOut[i] = ekJ0[i] ^ sBlock[i];
    }
}

static int addPkcs7PaddingInPlace(unsigned char* plaintext, int plaintextLen) {
    int paddedLength = ROUND_TO_PKCS7_PADDED_LEN(plaintextLen);
    unsigned char paddingByte = (unsigned char)(16 - (plaintextLen % 16));
    memset(&plaintext[plaintextLen], paddingByte, (size_t)(paddedLength - plaintextLen));
    return paddedLength;
}

static bool ensureCbcState(EVP_CIPHER_CTX* c, bool isEncrypt,
                           const unsigned char* key, int keyLength,
                           const unsigned char* iv, bool resetIv) {
    bool keyChanged = !c->keyScheduleReady || c->keyLength != keyLength ||
                      memcmp(c->key, key, (size_t)keyLength) != 0;
    if (!aesExpandKey(c, key, keyLength)) {
        return false;
    }

    if (!c->cbcActive || c->cbcIsEncrypt != isEncrypt || keyChanged || resetIv) {
        memcpy(c->cbcIv, iv, 16);
        c->cbcPendingLen = 0;
        c->cbcActive = true;
        c->cbcIsEncrypt = isEncrypt;
        c->currentAlgorithm = ALGORITHM_AES_CBC;
    }

    return true;
}

static bool isReplayedMessage(PPLT_CRYPTO_CONTEXT ctx, int algorithm, int flags,
                              unsigned char replayWindowIndex, unsigned int sequenceNumber) {
    if (algorithm == ALGORITHM_AES_CBC || (flags & CIPHER_FLAG_NO_REPLAY_CHECK)) {
        return false;
    }

    if (replayWindowIndex >= ctx->replayWindowCount) {
        LC_ASSERT(false);
        return true;
    }

    PREPLAY_WINDOW window = &ctx->replayWindows[replayWindowIndex];
    if (!window->decryptedAuthedMessage) {
        return false;
    }

    uint32_t diff = sequenceNumber - window->lastDecryptedAuthedSeqNum;
    if (diff > 0 && diff < 0x80000000U) {
        return false;
    }

    if (diff == 0) {
        return true;
    }

    uint32_t offset = window->lastDecryptedAuthedSeqNum - sequenceNumber;
    if (offset >= REPLAY_WINDOW_SIZE) {
        return true;
    }

    int wordIndex = (int)(offset / 64);
    int bitIndex = (int)(offset % 64);
    return (window->replayWindow[wordIndex] & ((uint64_t)1 << bitIndex)) != 0;
}

static void shiftReplayWindow(PREPLAY_WINDOW window, uint32_t shift) {
    if (shift >= REPLAY_WINDOW_SIZE) {
        memset(window->replayWindow, 0, sizeof(window->replayWindow));
        window->replayWindow[0] = 1;
        return;
    }

    int wordShift = (int)(shift / 64);
    int bitShift = (int)(shift % 64);

    for (int i = REPLAY_WINDOW_WORDS - 1; i >= 0; --i) {
        uint64_t val = 0;
        if (i >= wordShift) {
            val = window->replayWindow[i - wordShift] << bitShift;
            if (bitShift > 0 && i > wordShift) {
                val |= window->replayWindow[i - wordShift - 1] >> (64 - bitShift);
            }
        }
        window->replayWindow[i] = val;
    }

    window->replayWindow[0] |= 1;
}

static void recordSuccessfulAuthenticatedDecryption(PPLT_CRYPTO_CONTEXT ctx, int flags,
                                                    unsigned char replayWindowIndex,
                                                    unsigned int sequenceNumber) {
    if (flags & CIPHER_FLAG_NO_REPLAY_CHECK) {
        return;
    }

    if (replayWindowIndex >= ctx->replayWindowCount) {
        LC_ASSERT(false);
        return;
    }

    PREPLAY_WINDOW window = &ctx->replayWindows[replayWindowIndex];
    if (!window->decryptedAuthedMessage) {
        window->decryptedAuthedMessage = true;
        window->lastDecryptedAuthedSeqNum = sequenceNumber;
        memset(window->replayWindow, 0, sizeof(window->replayWindow));
        window->replayWindow[0] = 1;
        return;
    }

    uint32_t diff = sequenceNumber - window->lastDecryptedAuthedSeqNum;
    if (diff > 0 && diff < 0x80000000U) {
        shiftReplayWindow(window, diff);
        window->lastDecryptedAuthedSeqNum = sequenceNumber;
    } else if (diff >= 0x80000000U) {
        uint32_t offset = window->lastDecryptedAuthedSeqNum - sequenceNumber;
        LC_ASSERT(offset < REPLAY_WINDOW_SIZE);
        int wordIndex = (int)(offset / 64);
        int bitIndex = (int)(offset % 64);
        window->replayWindow[wordIndex] |= ((uint64_t)1 << bitIndex);
    }
}

bool PltEncryptMessage(PPLT_CRYPTO_CONTEXT ctx, int algorithm, int flags,
                       unsigned char* key, int keyLength,
                       unsigned char* iv, int ivLength,
                       unsigned char* tag, int tagLength,
                       unsigned char* inputData, int inputDataLength,
                       unsigned char* outputData, int* outputDataLength) {
    if (!ctx || !ctx->ctx || !key || !outputDataLength || inputDataLength < 0) {
        return false;
    }
    if (inputDataLength > 0 && (!inputData || !outputData)) {
        return false;
    }

    EVP_CIPHER_CTX* c = ctx->ctx;

    if (algorithm == ALGORITHM_AES_GCM) {
        if (!tag || tagLength <= 0 || tagLength > 16 || !iv || ivLength <= 0) {
            return false;
        }
        if (!ensureGcmKey(c, key, keyLength)) {
            return false;
        }

        uint8_t j0[16];
        gcmDeriveJ0(c, iv, (size_t)ivLength, j0);

        uint8_t icb[16];
        memcpy(icb, j0, 16);
        inc32(icb);

        gcmGctr(c, icb, inputData, outputData, (size_t)inputDataLength);

        uint8_t fullTag[16];
        gcmComputeTag(c, j0, outputData, (size_t)inputDataLength, fullTag);

        memcpy(tag, fullTag, (size_t)tagLength);
        ctx->initialized = true;
        *outputDataLength = inputDataLength;
        return true;
    } else if (algorithm == ALGORITHM_AES_CBC) {
        if (!iv || ivLength != 16) {
            return false;
        }

        const bool padInPlace = (flags & CIPHER_FLAG_PAD_TO_BLOCK_SIZE) != 0;
        const bool finish = (flags & CIPHER_FLAG_FINISH) != 0;
        const bool resetIv = !ctx->initialized || ((flags & CIPHER_FLAG_RESET_IV) != 0);

        if (!ensureCbcState(c, true, key, keyLength, iv, resetIv)) {
            return false;
        }
        ctx->initialized = true;

        if (padInPlace) {
            inputDataLength = addPkcs7PaddingInPlace(inputData, inputDataLength);
        }

        int outOffset = 0;
        int inOffset = 0;

        while (inOffset < inputDataLength) {
            int need = 16 - c->cbcPendingLen;
            int avail = inputDataLength - inOffset;
            int take = avail < need ? avail : need;
            memcpy(c->cbcPending + c->cbcPendingLen, inputData + inOffset, (size_t)take);
            c->cbcPendingLen += take;
            inOffset += take;

            if (c->cbcPendingLen == 16) {
                uint8_t xored[16];
                for (int i = 0; i < 16; ++i) {
                    xored[i] = c->cbcPending[i] ^ c->cbcIv[i];
                }
                aesEncryptBlock(c, xored, outputData + outOffset);
                memcpy(c->cbcIv, outputData + outOffset, 16);
                outOffset += 16;
                c->cbcPendingLen = 0;
            }
        }

        if (finish) {
            if (!padInPlace) {
                uint8_t padByte = (uint8_t)(16 - c->cbcPendingLen);
                memset(c->cbcPending + c->cbcPendingLen, padByte, (size_t)(16 - c->cbcPendingLen));
                uint8_t xored[16];
                for (int i = 0; i < 16; ++i) {
                    xored[i] = c->cbcPending[i] ^ c->cbcIv[i];
                }
                aesEncryptBlock(c, xored, outputData + outOffset);
                memcpy(c->cbcIv, outputData + outOffset, 16);
                outOffset += 16;
                c->cbcPendingLen = 0;
            } else if (c->cbcPendingLen != 0) {
                c->cbcActive = false;
                return false;
            }
            c->cbcActive = false;
        }

        *outputDataLength = outOffset;
        return true;
    }

    LC_ASSERT(false);
    return false;
}

bool PltDecryptMessage(PPLT_CRYPTO_CONTEXT ctx, int algorithm, int flags,
                       unsigned char replayWindowIndex,
                       unsigned int sequenceNumber,
                       unsigned char* key, int keyLength,
                       unsigned char* iv, int ivLength,
                       unsigned char* tag, int tagLength,
                       unsigned char* inputData, int inputDataLength,
                       unsigned char* outputData, int* outputDataLength) {
    if (!ctx || !ctx->ctx || !key || !outputDataLength || inputDataLength < 0) {
        return false;
    }
    if (inputDataLength > 0 && (!inputData || !outputData)) {
        return false;
    }

    if (isReplayedMessage(ctx, algorithm, flags, replayWindowIndex, sequenceNumber)) {
        return false;
    }

    EVP_CIPHER_CTX* c = ctx->ctx;

    if (algorithm == ALGORITHM_AES_GCM) {
        if (!tag || tagLength <= 0 || tagLength > 16 || !iv || ivLength <= 0) {
            return false;
        }
        if (!ensureGcmKey(c, key, keyLength)) {
            return false;
        }

        uint8_t j0[16];
        gcmDeriveJ0(c, iv, (size_t)ivLength, j0);

        uint8_t expectedTag[16];
        gcmComputeTag(c, j0, inputData, (size_t)inputDataLength, expectedTag);

        // Constant-time authentication tag comparison before decrypting
        uint8_t diff = 0;
        for (int i = 0; i < tagLength; ++i) {
            diff |= (uint8_t)(expectedTag[i] ^ tag[i]);
        }
        if (diff != 0) {
            return false;
        }

        uint8_t icb[16];
        memcpy(icb, j0, 16);
        inc32(icb);

        gcmGctr(c, icb, inputData, outputData, (size_t)inputDataLength);

        ctx->initialized = true;
        recordSuccessfulAuthenticatedDecryption(ctx, flags, replayWindowIndex, sequenceNumber);
        *outputDataLength = inputDataLength;
        return true;
    } else if (algorithm == ALGORITHM_AES_CBC) {
        if (!iv || ivLength != 16) {
            return false;
        }

        const bool finish = (flags & CIPHER_FLAG_FINISH) != 0;
        const bool resetIv = !ctx->initialized || ((flags & CIPHER_FLAG_RESET_IV) != 0);

        if (!ensureCbcState(c, false, key, keyLength, iv, resetIv)) {
            return false;
        }
        ctx->initialized = true;

        if (finish) {
            const int totalBytes = c->cbcPendingLen + inputDataLength;
            if (totalBytes < 16 || (totalBytes % 16) != 0) {
                c->cbcActive = false;
                return false;
            }
        }

        int outOffset = 0;
        int inOffset = 0;

        while (inOffset < inputDataLength) {
            int need = 16 - c->cbcPendingLen;
            int avail = inputDataLength - inOffset;
            int take = avail < need ? avail : need;
            memcpy(c->cbcPending + c->cbcPendingLen, inputData + inOffset, (size_t)take);
            c->cbcPendingLen += take;
            inOffset += take;

            if (c->cbcPendingLen == 16) {
                uint8_t plain[16];
                aesDecryptBlock(c, c->cbcPending, plain);
                for (int i = 0; i < 16; ++i) {
                    plain[i] ^= c->cbcIv[i];
                }
                memcpy(c->cbcIv, c->cbcPending, 16);
                c->cbcPendingLen = 0;

                const bool isLastFinishBlock = finish && (inOffset == inputDataLength);
                if (isLastFinishBlock) {
                    const uint8_t pad = plain[15];
                    uint8_t bad = (pad == 0 || pad > 16) ? 1 : 0;
                    for (int i = 0; i < 16; ++i) {
                        uint8_t inPad = (i >= (16 - (int)pad)) ? 1 : 0;
                        bad |= (uint8_t)((plain[i] ^ pad) * inPad);
                    }
                    if (bad != 0) {
                        c->cbcActive = false;
                        return false;
                    }
                    const int dataBytes = 16 - (int)pad;
                    if (dataBytes > 0) {
                        memcpy(outputData + outOffset, plain, (size_t)dataBytes);
                        outOffset += dataBytes;
                    }
                } else {
                    memcpy(outputData + outOffset, plain, 16);
                    outOffset += 16;
                }
            }
        }

        if (finish) {
            c->cbcActive = false;
        }

        *outputDataLength = outOffset;
        return true;
    }

    LC_ASSERT(false);
    return false;
}

PPLT_CRYPTO_CONTEXT PltCreateCryptoContext(unsigned char replayWindowCount) {
    PPLT_CRYPTO_CONTEXT ctx = (PPLT_CRYPTO_CONTEXT)calloc(
        1,
        sizeof(*ctx) + ((size_t)replayWindowCount * sizeof(REPLAY_WINDOW)));
    if (!ctx) {
        return NULL;
    }

    ctx->replayWindowCount = replayWindowCount;
    ctx->ctx = (EVP_CIPHER_CTX*)calloc(1, sizeof(EVP_CIPHER_CTX));
    if (!ctx->ctx) {
        free(ctx);
        return NULL;
    }

    return ctx;
}

void PltDestroyCryptoContext(PPLT_CRYPTO_CONTEXT ctx) {
    if (!ctx) {
        return;
    }

    if (ctx->ctx) {
        memset(ctx->ctx->key, 0, sizeof(ctx->ctx->key));
        memset(ctx->ctx->roundKeys, 0, sizeof(ctx->ctx->roundKeys));
        memset(ctx->ctx->cbcIv, 0, sizeof(ctx->ctx->cbcIv));
        memset(ctx->ctx->cbcPending, 0, sizeof(ctx->ctx->cbcPending));
        free(ctx->ctx);
        ctx->ctx = NULL;
    }

    free(ctx);
}

void PltGenerateRandomData(unsigned char* data, int length) {
    if (!data || length <= 0) {
        return;
    }

    size_t offset = 0;
    const size_t total = (size_t)length;
    while (offset < total) {
        ssize_t n = getrandom(data + offset, total - offset, 0);
        if (n > 0) {
            offset += (size_t)n;
            continue;
        }
        if (n < 0 && errno == EINTR) {
            continue;
        }
        break;
    }

    if (offset < total) {
        int fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            while (offset < total) {
                ssize_t n = read(fd, data + offset, total - offset);
                if (n > 0) {
                    offset += (size_t)n;
                } else if (n < 0 && errno == EINTR) {
                    continue;
                } else {
                    break;
                }
            }
            close(fd);
        }
    }
}
