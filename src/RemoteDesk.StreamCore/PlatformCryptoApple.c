#include <CommonCrypto/CommonCryptor.h>
#include <Security/SecRandom.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "Limelight-internal.h"

struct evp_cipher_ctx_st {
    int currentAlgorithm;
    int keyLength;
    uint8_t key[32];

    // Cached AES-ECB cryptor and GHASH subkey H = AES_K(0^128) for AES-GCM
    CCCryptorRef aesEcbCryptor;
    uint64_t ghashHHi;
    uint64_t ghashHLo;
    bool gcmReady;

    // Stateful AES-CBC cryptor
    CCCryptorRef cbcCryptor;
    CCOperation cbcOp;
    CCPadding cbcPadding;
    bool cbcActive;
};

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

static inline void inc32(uint8_t counterBlock[16]) {
    uint32_t c = ((uint32_t)counterBlock[12] << 24) |
                 ((uint32_t)counterBlock[13] << 16) |
                 ((uint32_t)counterBlock[14] << 8)  |
                 ((uint32_t)counterBlock[15]);
    c += 1u;
    counterBlock[12] = (uint8_t)(c >> 24);
    counterBlock[13] = (uint8_t)(c >> 16);
    counterBlock[14] = (uint8_t)(c >> 8);
    counterBlock[15] = (uint8_t)(c);
}

// Constant-time multiplication in GF(2^128) per NIST SP 800-38D Algorithm 1.
// Polynomial: x^128 + x^7 + x^2 + x + 1 (reduction constant 0xE1 << 56 on hi word).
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

static bool aesEcbEncryptBlocks(CCCryptorRef cryptor, const uint8_t* inBlocks, uint8_t* outBlocks, size_t byteLen) {
    size_t moved = 0;
    CCCryptorStatus st = CCCryptorUpdate(cryptor, inBlocks, byteLen, outBlocks, byteLen, &moved);
    return st == kCCSuccess && moved == byteLen;
}

static bool ensureGcmKey(EVP_CIPHER_CTX* c, const unsigned char* key, int keyLength) {
    if (keyLength != kCCKeySizeAES128 && keyLength != kCCKeySizeAES192 && keyLength != kCCKeySizeAES256) {
        return false;
    }

    if (c->gcmReady && c->keyLength == keyLength && memcmp(c->key, key, (size_t)keyLength) == 0) {
        return true;
    }

    if (c->aesEcbCryptor != NULL) {
        CCCryptorRelease(c->aesEcbCryptor);
        c->aesEcbCryptor = NULL;
    }
    c->gcmReady = false;

    CCCryptorStatus st = CCCryptorCreateWithMode(
        kCCEncrypt,
        kCCModeECB,
        kCCAlgorithmAES,
        ccNoPadding,
        NULL,
        key,
        (size_t)keyLength,
        NULL,
        0,
        0,
        0,
        &c->aesEcbCryptor);
    if (st != kCCSuccess || c->aesEcbCryptor == NULL) {
        c->aesEcbCryptor = NULL;
        return false;
    }

    uint8_t zeroBlock[16];
    uint8_t hBlock[16];
    memset(zeroBlock, 0, sizeof(zeroBlock));
    if (!aesEcbEncryptBlocks(c->aesEcbCryptor, zeroBlock, hBlock, 16)) {
        CCCryptorRelease(c->aesEcbCryptor);
        c->aesEcbCryptor = NULL;
        return false;
    }

    memcpy(c->key, key, (size_t)keyLength);
    c->keyLength = keyLength;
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

static bool gcmGctr(const EVP_CIPHER_CTX* c, const uint8_t icb[16],
                    const uint8_t* input, uint8_t* output, size_t len) {
    if (len == 0) {
        return true;
    }

    uint8_t cb[16];
    memcpy(cb, icb, 16);

    // Process up to 32 AES blocks (512 bytes) per CommonCrypto call to minimize overhead
    // while strictly adhering to NIST SP 800-38D 32-bit counter wrapping (inc32).
    enum { BATCH_BLOCKS = 32 };
    uint8_t counterBatch[BATCH_BLOCKS * 16];
    uint8_t keystreamBatch[BATCH_BLOCKS * 16];

    size_t offset = 0;
    while (offset < len) {
        size_t remaining = len - offset;
        size_t blocks = (remaining + 15) / 16;
        if (blocks > BATCH_BLOCKS) {
            blocks = BATCH_BLOCKS;
        }

        for (size_t b = 0; b < blocks; ++b) {
            memcpy(counterBatch + b * 16, cb, 16);
            inc32(cb);
        }

        if (!aesEcbEncryptBlocks(c->aesEcbCryptor, counterBatch, keystreamBatch, blocks * 16)) {
            return false;
        }

        size_t chunkBytes = remaining < (blocks * 16) ? remaining : (blocks * 16);
        for (size_t i = 0; i < chunkBytes; ++i) {
            output[offset + i] = input[offset + i] ^ keystreamBatch[i];
        }
        offset += chunkBytes;
    }

    return true;
}

static bool gcmComputeTag(const EVP_CIPHER_CTX* c, const uint8_t j0[16],
                          const uint8_t* ciphertext, size_t ctLen, uint8_t tagOut[16]) {
    uint64_t yHi = 0;
    uint64_t yLo = 0;

    if (ctLen > 0) {
        ghashUpdate(&yHi, &yLo, c->ghashHHi, c->ghashHLo, ciphertext, ctLen);
    }

    uint8_t lenBlock[16];
    storeBe64(lenBlock, 0ULL); // AAD length is always 0 in moonlight-common-c
    storeBe64(lenBlock + 8, (uint64_t)ctLen * 8ULL);
    ghashUpdate(&yHi, &yLo, c->ghashHHi, c->ghashHLo, lenBlock, 16);

    uint8_t sBlock[16];
    storeBe64(sBlock, yHi);
    storeBe64(sBlock + 8, yLo);

    uint8_t ekJ0[16];
    if (!aesEcbEncryptBlocks(c->aesEcbCryptor, j0, ekJ0, 16)) {
        return false;
    }

    for (int i = 0; i < 16; ++i) {
        tagOut[i] = ekJ0[i] ^ sBlock[i];
    }
    return true;
}

static int addPkcs7PaddingInPlace(unsigned char* plaintext, int plaintextLen) {
    int paddedLength = ROUND_TO_PKCS7_PADDED_LEN(plaintextLen);
    unsigned char paddingByte = (unsigned char)(16 - (plaintextLen % 16));
    memset(&plaintext[plaintextLen], paddingByte, (size_t)(paddedLength - plaintextLen));
    return paddedLength;
}

static bool ensureCbcCryptor(EVP_CIPHER_CTX* c, CCOperation op, CCPadding padding,
                             const unsigned char* key, int keyLength,
                             const unsigned char* iv, bool resetIv) {
    if (keyLength != kCCKeySizeAES128 && keyLength != kCCKeySizeAES192 && keyLength != kCCKeySizeAES256) {
        return false;
    }

    bool needRecreate = !c->cbcActive ||
                        c->cbcCryptor == NULL ||
                        c->cbcOp != op ||
                        c->cbcPadding != padding ||
                        c->keyLength != keyLength ||
                        memcmp(c->key, key, (size_t)keyLength) != 0;

    if (needRecreate || resetIv) {
        if (c->cbcCryptor != NULL) {
            CCCryptorRelease(c->cbcCryptor);
            c->cbcCryptor = NULL;
        }
        c->cbcActive = false;

        CCCryptorStatus st = CCCryptorCreateWithMode(
            op,
            kCCModeCBC,
            kCCAlgorithmAES,
            padding,
            iv,
            key,
            (size_t)keyLength,
            NULL,
            0,
            0,
            0,
            &c->cbcCryptor);
        if (st != kCCSuccess || c->cbcCryptor == NULL) {
            c->cbcCryptor = NULL;
            return false;
        }

        memcpy(c->key, key, (size_t)keyLength);
        c->keyLength = keyLength;
        c->cbcOp = op;
        c->cbcPadding = padding;
        c->cbcActive = true;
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
    }
    else if (diff >= 0x80000000U) {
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

        if (!gcmGctr(c, icb, inputData, outputData, (size_t)inputDataLength)) {
            return false;
        }

        uint8_t fullTag[16];
        if (!gcmComputeTag(c, j0, outputData, (size_t)inputDataLength, fullTag)) {
            return false;
        }

        memcpy(tag, fullTag, (size_t)tagLength);
        ctx->initialized = true;
        *outputDataLength = inputDataLength;
        return true;
    }
    else if (algorithm == ALGORITHM_AES_CBC) {
        if (!iv || ivLength != 16) {
            return false;
        }

        const bool padInPlace = (flags & CIPHER_FLAG_PAD_TO_BLOCK_SIZE) != 0;
        const bool finish = (flags & CIPHER_FLAG_FINISH) != 0;
        const CCPadding ccPad = padInPlace ? ccNoPadding : ccPKCS7Padding;
        const bool resetIv = !ctx->initialized || ((flags & CIPHER_FLAG_RESET_IV) != 0);

        if (!ensureCbcCryptor(c, kCCEncrypt, ccPad, key, keyLength, iv, resetIv)) {
            return false;
        }
        ctx->initialized = true;

        if (padInPlace) {
            inputDataLength = addPkcs7PaddingInPlace(inputData, inputDataLength);
        }

        const size_t maxOut = finish
            ? (size_t)ROUND_TO_PKCS7_PADDED_LEN(inputDataLength)
            : (size_t)inputDataLength;
        size_t moved = 0;
        CCCryptorStatus st = CCCryptorUpdate(
            c->cbcCryptor,
            inputData,
            (size_t)inputDataLength,
            outputData,
            maxOut,
            &moved);
        if (st != kCCSuccess) {
            c->cbcActive = false;
            return false;
        }

        if (finish) {
            size_t finalMoved = 0;
            st = CCCryptorFinal(
                c->cbcCryptor,
                outputData + moved,
                maxOut - moved,
                &finalMoved);
            c->cbcActive = false;
            if (st != kCCSuccess) {
                return false;
            }
            moved += finalMoved;
        }

        *outputDataLength = (int)moved;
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
        if (!gcmComputeTag(c, j0, inputData, (size_t)inputDataLength, expectedTag)) {
            return false;
        }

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

        if (!gcmGctr(c, icb, inputData, outputData, (size_t)inputDataLength)) {
            return false;
        }

        ctx->initialized = true;
        recordSuccessfulAuthenticatedDecryption(ctx, flags, replayWindowIndex, sequenceNumber);
        *outputDataLength = inputDataLength;
        return true;
    }
    else if (algorithm == ALGORITHM_AES_CBC) {
        if (!iv || ivLength != 16) {
            return false;
        }

        const bool finish = (flags & CIPHER_FLAG_FINISH) != 0;
        const CCPadding ccPad = finish ? ccPKCS7Padding : ccNoPadding;
        const bool resetIv = !ctx->initialized || ((flags & CIPHER_FLAG_RESET_IV) != 0);

        if (!ensureCbcCryptor(c, kCCDecrypt, ccPad, key, keyLength, iv, resetIv)) {
            return false;
        }
        ctx->initialized = true;

        const size_t maxOut = finish
            ? (size_t)ROUND_TO_PKCS7_PADDED_LEN(inputDataLength)
            : (size_t)inputDataLength;
        size_t moved = 0;
        CCCryptorStatus st = CCCryptorUpdate(
            c->cbcCryptor,
            inputData,
            (size_t)inputDataLength,
            outputData,
            maxOut,
            &moved);
        if (st != kCCSuccess) {
            c->cbcActive = false;
            return false;
        }

        if (finish) {
            size_t finalMoved = 0;
            st = CCCryptorFinal(
                c->cbcCryptor,
                outputData + moved,
                maxOut - moved,
                &finalMoved);
            c->cbcActive = false;
            if (st != kCCSuccess) {
                return false;
            }
            moved += finalMoved;
        }

        *outputDataLength = (int)moved;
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
        if (ctx->ctx->aesEcbCryptor != NULL) {
            CCCryptorRelease(ctx->ctx->aesEcbCryptor);
            ctx->ctx->aesEcbCryptor = NULL;
        }
        if (ctx->ctx->cbcCryptor != NULL) {
            CCCryptorRelease(ctx->ctx->cbcCryptor);
            ctx->ctx->cbcCryptor = NULL;
        }
        memset(ctx->ctx->key, 0, sizeof(ctx->ctx->key));
        free(ctx->ctx);
        ctx->ctx = NULL;
    }

    free(ctx);
}

void PltGenerateRandomData(unsigned char* data, int length) {
    if (data && length > 0) {
        (void)SecRandomCopyBytes(kSecRandomDefault, (size_t)length, data);
    }
}
