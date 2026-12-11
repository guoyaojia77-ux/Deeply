#include <jni.h>
#include <cstdint>
#include <cstddef>
#include <cstring>
#include <cstdlib>
#include <string>
#include <vector>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

#include "shield_salt.h"

#ifndef DEEPLY_RELEASE_MODE
#define DEEPLY_RELEASE_MODE 0
#endif

namespace {

// ---------------------------------------------------------------------------
// Secure memory wipe & obfuscated string decoding
// ---------------------------------------------------------------------------

void secureWipe(void* ptr, size_t len) {
    volatile uint8_t* p = static_cast<volatile uint8_t*>(ptr);
    while (len--) {
        *p++ = 0;
    }
}

std::string decodeObf(const uint8_t* data, const uint8_t* mask, size_t len, uint8_t seed) {
    std::string out(len, '\0');
    for (size_t i = 0; i < len; ++i) {
        out[i] = static_cast<char>(data[i] ^ mask[i] ^ static_cast<uint8_t>((i * 29u + seed) & 0xffu));
    }
    return out;
}

void reconstructSalt(uint8_t out[32]) {
    for (size_t i = 0; i < 32; ++i) {
        out[i] = kSaltA[i] ^ kSaltB[i] ^ static_cast<uint8_t>((kSaltC[i] + i * 17u) & 0xffu);
    }
}

// ---------------------------------------------------------------------------
// FIPS 180-4 SHA-256
// ---------------------------------------------------------------------------

static constexpr uint32_t kSha256K[64] = {
    0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
    0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u, 0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
    0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
    0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
    0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u, 0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
    0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
    0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
    0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u, 0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u,
};

inline uint32_t rotr32(uint32_t x, unsigned n) {
    return (x >> n) | (x << (32u - n));
}

struct Sha256 {
    uint32_t h[8];
    uint8_t buf[64];
    size_t bufLen;
    uint64_t totalBytes;

    void init() {
        h[0] = 0x6a09e667u; h[1] = 0xbb67ae85u; h[2] = 0x3c6ef372u; h[3] = 0xa54ff53au;
        h[4] = 0x510e527fu; h[5] = 0x9b05688cu; h[6] = 0x1f83d9abu; h[7] = 0x5be0cd19u;
        bufLen = 0;
        totalBytes = 0;
    }

    void compress(const uint8_t block[64]) {
        uint32_t w[64];
        for (int i = 0; i < 16; ++i) {
            w[i] = (static_cast<uint32_t>(block[i * 4]) << 24) |
                   (static_cast<uint32_t>(block[i * 4 + 1]) << 16) |
                   (static_cast<uint32_t>(block[i * 4 + 2]) << 8) |
                   static_cast<uint32_t>(block[i * 4 + 3]);
        }
        for (int i = 16; i < 64; ++i) {
            uint32_t s0 = rotr32(w[i - 15], 7) ^ rotr32(w[i - 15], 18) ^ (w[i - 15] >> 3);
            uint32_t s1 = rotr32(w[i - 2], 17) ^ rotr32(w[i - 2], 19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16] + s0 + w[i - 7] + s1;
        }
        uint32_t a = h[0], b = h[1], c = h[2], d = h[3];
        uint32_t e = h[4], f = h[5], g = h[6], hh = h[7];
        for (int i = 0; i < 64; ++i) {
            uint32_t S1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25);
            uint32_t ch = (e & f) ^ ((~e) & g);
            uint32_t temp1 = hh + S1 + ch + kSha256K[i] + w[i];
            uint32_t S0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22);
            uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
            uint32_t temp2 = S0 + maj;
            hh = g; g = f; f = e; e = d + temp1;
            d = c; c = b; b = a; a = temp1 + temp2;
        }
        h[0] += a; h[1] += b; h[2] += c; h[3] += d;
        h[4] += e; h[5] += f; h[6] += g; h[7] += hh;
    }

    void update(const uint8_t* data, size_t len) {
        totalBytes += len;
        while (len > 0) {
            size_t take = 64 - bufLen;
            if (take > len) take = len;
            std::memcpy(buf + bufLen, data, take);
            bufLen += take;
            data += take;
            len -= take;
            if (bufLen == 64) {
                compress(buf);
                bufLen = 0;
            }
        }
    }

    void finish(uint8_t out[32]) {
        uint64_t bits = totalBytes * 8u;
        uint8_t pad = 0x80;
        update(&pad, 1);
        uint8_t zero = 0;
        while (bufLen != 56) {
            update(&zero, 1);
        }
        uint8_t lenBe[8];
        for (int i = 0; i < 8; ++i) {
            lenBe[7 - i] = static_cast<uint8_t>((bits >> (i * 8)) & 0xffu);
        }
        update(lenBe, 8);
        for (int i = 0; i < 8; ++i) {
            out[i * 4]     = static_cast<uint8_t>((h[i] >> 24) & 0xffu);
            out[i * 4 + 1] = static_cast<uint8_t>((h[i] >> 16) & 0xffu);
            out[i * 4 + 2] = static_cast<uint8_t>((h[i] >> 8) & 0xffu);
            out[i * 4 + 3] = static_cast<uint8_t>(h[i] & 0xffu);
        }
    }
};

void sha256(const uint8_t* data, size_t len, uint8_t out[32]) {
    Sha256 ctx;
    ctx.init();
    ctx.update(data, len);
    ctx.finish(out);
    secureWipe(&ctx, sizeof(ctx));
}

// ---------------------------------------------------------------------------
// RFC 8439 ChaCha20-Poly1305 AEAD
// ---------------------------------------------------------------------------

inline uint32_t rotl32(uint32_t x, unsigned n) {
    return (x << n) | (x >> (32u - n));
}

inline uint32_t load32Le(const uint8_t* p) {
    return static_cast<uint32_t>(p[0]) |
           (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) |
           (static_cast<uint32_t>(p[3]) << 24);
}

inline uint64_t load64Le(const uint8_t* p) {
    return static_cast<uint64_t>(load32Le(p)) |
           (static_cast<uint64_t>(load32Le(p + 4)) << 32);
}

inline void store32Le(uint8_t* p, uint32_t v) {
    p[0] = static_cast<uint8_t>(v & 0xffu);
    p[1] = static_cast<uint8_t>((v >> 8) & 0xffu);
    p[2] = static_cast<uint8_t>((v >> 16) & 0xffu);
    p[3] = static_cast<uint8_t>((v >> 24) & 0xffu);
}

inline void quarterRound(uint32_t s[16], int a, int b, int c, int d) {
    s[a] += s[b]; s[d] = rotl32(s[d] ^ s[a], 16);
    s[c] += s[d]; s[b] = rotl32(s[b] ^ s[c], 12);
    s[a] += s[b]; s[d] = rotl32(s[d] ^ s[a], 8);
    s[c] += s[d]; s[b] = rotl32(s[b] ^ s[c], 7);
}

void chacha20Block(const uint8_t key[32], uint32_t counter, const uint8_t nonce[12], uint8_t out[64]) {
    uint32_t st[16];
    st[0] = 0x61707865u;
    st[1] = 0x3320646eu;
    st[2] = 0x79622d32u;
    st[3] = 0x6b206574u;
    for (int i = 0; i < 8; ++i) st[4 + i] = load32Le(key + i * 4);
    st[12] = counter;
    st[13] = load32Le(nonce);
    st[14] = load32Le(nonce + 4);
    st[15] = load32Le(nonce + 8);

    uint32_t w[16];
    std::memcpy(w, st, sizeof(st));
    for (int i = 0; i < 10; ++i) {
        quarterRound(w, 0, 4, 8, 12);
        quarterRound(w, 1, 5, 9, 13);
        quarterRound(w, 2, 6, 10, 14);
        quarterRound(w, 3, 7, 11, 15);
        quarterRound(w, 0, 5, 10, 15);
        quarterRound(w, 1, 6, 11, 12);
        quarterRound(w, 2, 7, 8, 13);
        quarterRound(w, 3, 4, 9, 14);
    }
    for (int i = 0; i < 16; ++i) {
        store32Le(out + i * 4, w[i] + st[i]);
    }
    secureWipe(st, sizeof(st));
    secureWipe(w, sizeof(w));
}

void poly1305AeadTag(const uint8_t otk[32], const uint8_t* aad, size_t aadLen,
                     const uint8_t* ct, size_t ctLen, uint8_t tag[16]) {
    const uint32_t r0 = (load32Le(otk + 0)) & 0x3ffffffu;
    const uint32_t r1 = (load32Le(otk + 3) >> 2) & 0x3ffff03u;
    const uint32_t r2 = (load32Le(otk + 6) >> 4) & 0x3ffc0ffu;
    const uint32_t r3 = (load32Le(otk + 9) >> 6) & 0x3f03fffu;
    const uint32_t r4 = (load32Le(otk + 12) >> 8) & 0x00fffffu;

    const uint32_t s1 = r1 * 5u;
    const uint32_t s2 = r2 * 5u;
    const uint32_t s3 = r3 * 5u;
    const uint32_t s4 = r4 * 5u;

    uint32_t h0 = 0, h1 = 0, h2 = 0, h3 = 0, h4 = 0;

    auto feedBlock16 = [&](const uint8_t m[16]) {
        h0 += (load32Le(m + 0)) & 0x3ffffffu;
        h1 += (load32Le(m + 3) >> 2) & 0x3ffffffu;
        h2 += (load32Le(m + 6) >> 4) & 0x3ffffffu;
        h3 += (load32Le(m + 9) >> 6) & 0x3ffffffu;
        h4 += (load32Le(m + 12) >> 8) | (1u << 24);

        uint64_t d0 = static_cast<uint64_t>(h0) * r0 + static_cast<uint64_t>(h1) * s4 +
                      static_cast<uint64_t>(h2) * s3 + static_cast<uint64_t>(h3) * s2 +
                      static_cast<uint64_t>(h4) * s1;
        uint64_t d1 = static_cast<uint64_t>(h0) * r1 + static_cast<uint64_t>(h1) * r0 +
                      static_cast<uint64_t>(h2) * s4 + static_cast<uint64_t>(h3) * s3 +
                      static_cast<uint64_t>(h4) * s2;
        uint64_t d2 = static_cast<uint64_t>(h0) * r2 + static_cast<uint64_t>(h1) * r1 +
                      static_cast<uint64_t>(h2) * r0 + static_cast<uint64_t>(h3) * s4 +
                      static_cast<uint64_t>(h4) * s3;
        uint64_t d3 = static_cast<uint64_t>(h0) * r3 + static_cast<uint64_t>(h1) * r2 +
                      static_cast<uint64_t>(h2) * r1 + static_cast<uint64_t>(h3) * r0 +
                      static_cast<uint64_t>(h4) * s4;
        uint64_t d4 = static_cast<uint64_t>(h0) * r4 + static_cast<uint64_t>(h1) * r3 +
                      static_cast<uint64_t>(h2) * r2 + static_cast<uint64_t>(h3) * r1 +
                      static_cast<uint64_t>(h4) * r0;

        uint32_t c = static_cast<uint32_t>(d0 >> 26); h0 = static_cast<uint32_t>(d0) & 0x3ffffffu;
        d1 += c; c = static_cast<uint32_t>(d1 >> 26); h1 = static_cast<uint32_t>(d1) & 0x3ffffffu;
        d2 += c; c = static_cast<uint32_t>(d2 >> 26); h2 = static_cast<uint32_t>(d2) & 0x3ffffffu;
        d3 += c; c = static_cast<uint32_t>(d3 >> 26); h3 = static_cast<uint32_t>(d3) & 0x3ffffffu;
        d4 += c; c = static_cast<uint32_t>(d4 >> 26); h4 = static_cast<uint32_t>(d4) & 0x3ffffffu;
        h0 += c * 5u; c = h0 >> 26; h0 &= 0x3ffffffu;
        h1 += c;
    };

    auto feedPadded = [&](const uint8_t* data, size_t len) {
        uint8_t blk[16];
        for (size_t off = 0; off < len; off += 16) {
            size_t take = (off + 16 <= len) ? 16 : (len - off);
            if (take == 16) {
                feedBlock16(data + off);
            } else {
                std::memset(blk, 0, 16);
                std::memcpy(blk, data + off, take);
                feedBlock16(blk);
            }
        }
    };

    feedPadded(aad, aadLen);
    feedPadded(ct, ctLen);

    uint8_t lens[16];
    uint64_t a64 = static_cast<uint64_t>(aadLen);
    uint64_t c64 = static_cast<uint64_t>(ctLen);
    for (int i = 0; i < 8; ++i) {
        lens[i] = static_cast<uint8_t>((a64 >> (i * 8)) & 0xffu);
        lens[8 + i] = static_cast<uint8_t>((c64 >> (i * 8)) & 0xffu);
    }
    feedBlock16(lens);

    uint32_t c;
    c = h1 >> 26; h1 &= 0x3ffffffu; h2 += c;
    c = h2 >> 26; h2 &= 0x3ffffffu; h3 += c;
    c = h3 >> 26; h3 &= 0x3ffffffu; h4 += c;
    c = h4 >> 26; h4 &= 0x3ffffffu; h0 += c * 5u;
    c = h0 >> 26; h0 &= 0x3ffffffu; h1 += c;

    uint32_t g0 = h0 + 5u; c = g0 >> 26; g0 &= 0x3ffffffu;
    uint32_t g1 = h1 + c;  c = g1 >> 26; g1 &= 0x3ffffffu;
    uint32_t g2 = h2 + c;  c = g2 >> 26; g2 &= 0x3ffffffu;
    uint32_t g3 = h3 + c;  c = g3 >> 26; g3 &= 0x3ffffffu;
    uint32_t g4 = h4 + c - (1u << 26);

    uint32_t mask = (g4 >> 31) - 1u;
    g0 &= mask; g1 &= mask; g2 &= mask; g3 &= mask; g4 &= mask;
    mask = ~mask;
    h0 = (h0 & mask) | g0;
    h1 = (h1 & mask) | g1;
    h2 = (h2 & mask) | g2;
    h3 = (h3 & mask) | g3;
    h4 = (h4 & mask) | g4;

    uint32_t f0 = (h0      ) | (h1 << 26);
    uint32_t f1 = (h1 >>  6) | (h2 << 20);
    uint32_t f2 = (h2 >> 12) | (h3 << 14);
    uint32_t f3 = (h3 >> 18) | (h4 <<  8);

    uint64_t t = static_cast<uint64_t>(f0) + load32Le(otk + 16);
    f0 = static_cast<uint32_t>(t); t >>= 32;
    t += static_cast<uint64_t>(f1) + load32Le(otk + 20);
    f1 = static_cast<uint32_t>(t); t >>= 32;
    t += static_cast<uint64_t>(f2) + load32Le(otk + 24);
    f2 = static_cast<uint32_t>(t); t >>= 32;
    t += static_cast<uint64_t>(f3) + load32Le(otk + 28);
    f3 = static_cast<uint32_t>(t);

    store32Le(tag + 0, f0);
    store32Le(tag + 4, f1);
    store32Le(tag + 8, f2);
    store32Le(tag + 12, f3);
}

bool chacha20Poly1305Decrypt(const uint8_t key[32], const uint8_t nonce[12],
                             const uint8_t* aad, size_t aadLen,
                             const uint8_t* ct, size_t ctLen,
                             const uint8_t tag[16], uint8_t* plainOut) {
    uint8_t blk0[64];
    chacha20Block(key, 0, nonce, blk0);

    uint8_t expected[16];
    poly1305AeadTag(blk0, aad, aadLen, ct, ctLen, expected);
    secureWipe(blk0, sizeof(blk0));

    uint8_t diff = 0;
    for (int i = 0; i < 16; ++i) {
        diff |= expected[i] ^ tag[i];
    }
    secureWipe(expected, sizeof(expected));
    if (diff != 0) return false;

    uint32_t counter = 1;
    uint8_t ks[64];
    for (size_t off = 0; off < ctLen; off += 64) {
        chacha20Block(key, counter++, nonce, ks);
        size_t take = (off + 64 <= ctLen) ? 64 : (ctLen - off);
        for (size_t i = 0; i < take; ++i) {
            plainOut[off + i] = ct[off + i] ^ ks[i];
        }
    }
    secureWipe(ks, sizeof(ks));
    return true;
}

// ---------------------------------------------------------------------------
// File & /proc helpers
// ---------------------------------------------------------------------------

bool readSmallFile(const std::string& path, std::string& out, size_t maxBytes = 256 * 1024) {
    int fd = ::open(path.c_str(), O_RDONLY);
    if (fd < 0) return false;
    out.clear();
    char buf[4096];
    while (out.size() < maxBytes) {
        ssize_t n = ::read(fd, buf, sizeof(buf));
        if (n <= 0) break;
        out.append(buf, static_cast<size_t>(n));
    }
    ::close(fd);
    return true;
}

bool preadAll(int fd, uint8_t* dst, size_t len, off_t offset) {
    size_t done = 0;
    while (done < len) {
        ssize_t n = ::pread(fd, dst + done, len - done, offset + static_cast<off_t>(done));
        if (n <= 0) return false;
        done += static_cast<size_t>(n);
    }
    return true;
}

bool containsCaseInsensitive(const std::string& hay, const std::string& needle) {
    if (needle.empty() || needle.size() > hay.size()) return false;
    for (size_t i = 0; i + needle.size() <= hay.size(); ++i) {
        bool ok = true;
        for (size_t j = 0; j < needle.size(); ++j) {
            char a = hay[i + j];
            char b = needle[j];
            if (a >= 'A' && a <= 'Z') a = static_cast<char>(a - 'A' + 'a');
            if (b >= 'A' && b <= 'Z') b = static_cast<char>(b - 'A' + 'a');
            if (a != b) { ok = false; break; }
        }
        if (ok) return true;
    }
    return false;
}

// ---------------------------------------------------------------------------
// Direct Disk APK Signature Scheme v2 / v3 Certificate Extractor
// ---------------------------------------------------------------------------

bool extractApkV2CertSha256(const std::string& apkPath, uint8_t outSha256[32]) {
    int fd = ::open(apkPath.c_str(), O_RDONLY);
    if (fd < 0) return false;

    struct stat st{};
    if (::fstat(fd, &st) != 0 || st.st_size < 64) {
        ::close(fd);
        return false;
    }
    const uint64_t fileSize = static_cast<uint64_t>(st.st_size);
    const size_t tailSize = static_cast<size_t>(fileSize < 65557u ? fileSize : 65557u);
    std::vector<uint8_t> tail(tailSize);
    if (!preadAll(fd, tail.data(), tailSize, static_cast<off_t>(fileSize - tailSize))) {
        ::close(fd);
        return false;
    }

    // Locate ZIP EOCD
    bool foundEocd = false;
    uint32_t cdOffset = 0;
    for (size_t pos = tailSize - 22; ; --pos) {
        if (tail[pos] == 0x50 && tail[pos + 1] == 0x4b &&
            tail[pos + 2] == 0x05 && tail[pos + 3] == 0x06) {
            uint16_t commentLen = static_cast<uint16_t>(tail[pos + 20]) |
                                  (static_cast<uint16_t>(tail[pos + 21]) << 8);
            if (pos + 22 + commentLen == tailSize) {
                cdOffset = load32Le(tail.data() + pos + 16);
                foundEocd = true;
                break;
            }
        }
        if (pos == 0) break;
    }
    if (!foundEocd || cdOffset < 32 || cdOffset > fileSize) {
        ::close(fd);
        return false;
    }

    // Read 24-byte APK Signing Block footer immediately before Central Directory
    uint8_t footer[24];
    if (!preadAll(fd, footer, 24, static_cast<off_t>(cdOffset - 24))) {
        ::close(fd);
        return false;
    }
    static constexpr uint8_t kSigMagic[16] = {
        0x41, 0x50, 0x4b, 0x20, 0x53, 0x69, 0x67, 0x20,
        0x42, 0x6c, 0x6f, 0x63, 0x6b, 0x20, 0x34, 0x32
    };
    if (std::memcmp(footer + 8, kSigMagic, 16) != 0) {
        ::close(fd);
        return false;
    }

    const uint64_t blockSizeFooter = load64Le(footer);
    if (blockSizeFooter < 32 || blockSizeFooter > 16u * 1024u * 1024u ||
        blockSizeFooter + 8 > cdOffset) {
        ::close(fd);
        return false;
    }
    const uint64_t blockStart = cdOffset - blockSizeFooter - 8;

    uint8_t headerSizeBuf[8];
    if (!preadAll(fd, headerSizeBuf, 8, static_cast<off_t>(blockStart))) {
        ::close(fd);
        return false;
    }
    if (load64Le(headerSizeBuf) != blockSizeFooter) {
        ::close(fd);
        return false;
    }

    const size_t pairsLen = static_cast<size_t>(blockSizeFooter - 24);
    std::vector<uint8_t> pairs(pairsLen);
    if (!preadAll(fd, pairs.data(), pairsLen, static_cast<off_t>(blockStart + 8))) {
        ::close(fd);
        return false;
    }
    ::close(fd);

    size_t off = 0;
    while (off + 12 <= pairsLen) {
        uint64_t pairLen = load64Le(pairs.data() + off);
        off += 8;
        if (pairLen < 4 || pairLen > pairsLen - off) break;
        uint32_t id = load32Le(pairs.data() + off);
        const uint8_t* val = pairs.data() + off + 4;
        const size_t valLen = static_cast<size_t>(pairLen - 4);
        off += static_cast<size_t>(pairLen);

        // 0x7109871a = APK Signature Scheme v2, 0xf05368c0 = v3, 0x1b93ad61 = v3.1
        if (id == 0x7109871au || id == 0xf05368c0u || id == 0x1b93ad61u) {
            if (valLen < 12) continue;
            size_t p = 0;
            uint32_t signersLen = load32Le(val + p); p += 4;
            if (signersLen < 8 || p + signersLen > valLen) continue;
            uint32_t signerLen = load32Le(val + p); p += 4;
            if (signerLen < 4 || p + signerLen > valLen) continue;
            uint32_t signedDataLen = load32Le(val + p); p += 4;
            if (signedDataLen < 8 || p + signedDataLen > valLen) continue;
            const uint8_t* sd = val + p;
            size_t sp = 0;
            uint32_t digestsLen = load32Le(sd + sp); sp += 4;
            if (sp + digestsLen + 4 > signedDataLen) continue;
            sp += digestsLen;
            uint32_t certsLen = load32Le(sd + sp); sp += 4;
            if (certsLen < 4 || sp + certsLen > signedDataLen) continue;
            uint32_t certLen = load32Le(sd + sp); sp += 4;
            if (certLen == 0 || sp + certLen > signedDataLen) continue;
            sha256(sd + sp, certLen, outSha256);
            return true;
        }
    }
    return false;
}

// ---------------------------------------------------------------------------
// JNI Helpers: PackageName, SourceDir, PackageManager Certificate
// ---------------------------------------------------------------------------

std::string jstringToStd(JNIEnv* env, jstring js) {
    if (!js) return {};
    const char* chars = env->GetStringUTFChars(js, nullptr);
    if (!chars) return {};
    std::string out(chars);
    env->ReleaseStringUTFChars(js, chars);
    return out;
}

void clearJniException(JNIEnv* env) {
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
    }
}

bool getJavaPkgAndSourceDir(JNIEnv* env, jobject context, std::string& outPkg, std::string& outSourceDir) {
    jclass ctxCls = env->GetObjectClass(context);
    if (!ctxCls) return false;
    jmethodID getPkg = env->GetMethodID(ctxCls, "getPackageName", "()Ljava/lang/String;");
    jmethodID getAppInfo = env->GetMethodID(ctxCls, "getApplicationInfo", "()Landroid/content/pm/ApplicationInfo;");
    if (!getPkg || !getAppInfo) {
        clearJniException(env);
        env->DeleteLocalRef(ctxCls);
        return false;
    }
    auto jPkg = static_cast<jstring>(env->CallObjectMethod(context, getPkg));
    clearJniException(env);
    outPkg = jstringToStd(env, jPkg);
    if (jPkg) env->DeleteLocalRef(jPkg);

    jobject appInfo = env->CallObjectMethod(context, getAppInfo);
    clearJniException(env);
    if (appInfo) {
        jclass aiCls = env->GetObjectClass(appInfo);
        jfieldID srcField = env->GetFieldID(aiCls, "sourceDir", "Ljava/lang/String;");
        if (srcField) {
            auto jSrc = static_cast<jstring>(env->GetObjectField(appInfo, srcField));
            outSourceDir = jstringToStd(env, jSrc);
            if (jSrc) env->DeleteLocalRef(jSrc);
        }
        clearJniException(env);
        env->DeleteLocalRef(aiCls);
        env->DeleteLocalRef(appInfo);
    }
    env->DeleteLocalRef(ctxCls);
    return !outPkg.empty() && !outSourceDir.empty();
}

bool getPmsCertSha256(JNIEnv* env, jobject context, const std::string& pkg, uint8_t outSha256[32]) {
    jclass buildVer = env->FindClass("android/os/Build$VERSION");
    if (!buildVer) { clearJniException(env); return false; }
    jfieldID sdkField = env->GetStaticFieldID(buildVer, "SDK_INT", "I");
    jint sdkInt = sdkField ? env->GetStaticIntField(buildVer, sdkField) : 24;
    env->DeleteLocalRef(buildVer);
    clearJniException(env);

    jclass ctxCls = env->GetObjectClass(context);
    jmethodID getPm = env->GetMethodID(ctxCls, "getPackageManager", "()Landroid/content/pm/PackageManager;");
    jobject pm = getPm ? env->CallObjectMethod(context, getPm) : nullptr;
    env->DeleteLocalRef(ctxCls);
    clearJniException(env);
    if (!pm) return false;

    jclass pmCls = env->GetObjectClass(pm);
    jmethodID getPi = env->GetMethodID(pmCls, "getPackageInfo", "(Ljava/lang/String;I)Landroid/content/pm/PackageInfo;");
    jstring jPkg = env->NewStringUTF(pkg.c_str());
    const jint flags = (sdkInt >= 28) ? 0x08000000 : 0x00000040;
    jobject pi = getPi ? env->CallObjectMethod(pm, getPi, jPkg, flags) : nullptr;
    env->DeleteLocalRef(jPkg);
    env->DeleteLocalRef(pmCls);
    env->DeleteLocalRef(pm);
    clearJniException(env);
    if (!pi) return false;

    jobjectArray sigArr = nullptr;
    jclass piCls = env->GetObjectClass(pi);
    if (sdkInt >= 28) {
        jfieldID siField = env->GetFieldID(piCls, "signingInfo", "Landroid/content/pm/SigningInfo;");
        jobject si = siField ? env->GetObjectField(pi, siField) : nullptr;
        clearJniException(env);
        if (si) {
            jclass siCls = env->GetObjectClass(si);
            jmethodID hasMulti = env->GetMethodID(siCls, "hasMultipleSigners", "()Z");
            jboolean multi = hasMulti ? env->CallBooleanMethod(si, hasMulti) : JNI_FALSE;
            clearJniException(env);
            jmethodID getSigs = env->GetMethodID(
                siCls,
                multi ? "getApkContentsSigners" : "getSigningCertificateHistory",
                "()[Landroid/content/pm/Signature;"
            );
            if (getSigs) {
                sigArr = static_cast<jobjectArray>(env->CallObjectMethod(si, getSigs));
            }
            clearJniException(env);
            env->DeleteLocalRef(siCls);
            env->DeleteLocalRef(si);
        }
    }
    if (!sigArr) {
        jfieldID sigsField = env->GetFieldID(piCls, "signatures", "[Landroid/content/pm/Signature;");
        if (sigsField) {
            sigArr = static_cast<jobjectArray>(env->GetObjectField(pi, sigsField));
        }
        clearJniException(env);
    }
    env->DeleteLocalRef(piCls);
    env->DeleteLocalRef(pi);

    if (!sigArr || env->GetArrayLength(sigArr) <= 0) {
        if (sigArr) env->DeleteLocalRef(sigArr);
        return false;
    }

    jobject sig0 = env->GetObjectArrayElement(sigArr, 0);
    env->DeleteLocalRef(sigArr);
    if (!sig0) return false;

    jclass sigCls = env->GetObjectClass(sig0);
    jmethodID toBytes = env->GetMethodID(sigCls, "toByteArray", "()[B");
    auto certArr = toBytes ? static_cast<jbyteArray>(env->CallObjectMethod(sig0, toBytes)) : nullptr;
    env->DeleteLocalRef(sigCls);
    env->DeleteLocalRef(sig0);
    clearJniException(env);
    if (!certArr) return false;

    jsize certLen = env->GetArrayLength(certArr);
    jbyte* certPtr = env->GetByteArrayElements(certArr, nullptr);
    bool ok = false;
    if (certPtr && certLen > 0) {
        sha256(reinterpret_cast<const uint8_t*>(certPtr), static_cast<size_t>(certLen), outSha256);
        ok = true;
    }
    if (certPtr) env->ReleaseByteArrayElements(certArr, certPtr, JNI_ABORT);
    env->DeleteLocalRef(certArr);
    return ok;
}

// ---------------------------------------------------------------------------
// Runtime Integrity Verification & Native Unseal
// ---------------------------------------------------------------------------

void checkSuspiciousMaps(const std::string& maps, const std::string& expectedPkg,
                         const std::string& sourceDir, std::string& outMappedApk, uint8_t& guard) {
    const std::string baseApkSuffix = decodeObf(kBaseApkData, kBaseApkMask, kBaseApkLen, kBaseApkSeed);
    outMappedApk.clear();

    size_t start = 0;
    while (start < maps.size()) {
        size_t end = maps.find('\n', start);
        if (end == std::string::npos) end = maps.size();
        size_t slash = maps.find('/', start);
        if (slash != std::string::npos && slash < end) {
            std::string path = maps.substr(slash, end - slash);
            if (path.size() >= baseApkSuffix.size() &&
                path.compare(path.size() - baseApkSuffix.size(), baseApkSuffix.size(), baseApkSuffix) == 0 &&
                path.find(expectedPkg) != std::string::npos) {
                if (outMappedApk.empty()) {
                    outMappedApk = path;
                }
            }
        }
        start = end + 1;
    }

    if (!outMappedApk.empty() && outMappedApk != sourceDir) {
        guard |= 0x02;
    }

#if DEEPLY_RELEASE_MODE
    auto checkSus = [&](const uint8_t* d, const uint8_t* m, size_t l, uint8_t s) {
        std::string tok = decodeObf(d, m, l, s);
        if (containsCaseInsensitive(maps, tok)) {
            guard |= 0x04;
        }
        secureWipe(&tok[0], tok.size());
    };
    checkSus(kSus0Data, kSus0Mask, kSus0Len, kSus0Seed);
    checkSus(kSus1Data, kSus1Mask, kSus1Len, kSus1Seed);
    checkSus(kSus2Data, kSus2Mask, kSus2Len, kSus2Seed);
    checkSus(kSus3Data, kSus3Mask, kSus3Len, kSus3Seed);
    checkSus(kSus4Data, kSus4Mask, kSus4Len, kSus4Seed);
    checkSus(kSus5Data, kSus5Mask, kSus5Len, kSus5Seed);
    checkSus(kSus6Data, kSus6Mask, kSus6Len, kSus6Seed);
    checkSus(kSus7Data, kSus7Mask, kSus7Len, kSus7Seed);
    checkSus(kSus8Data, kSus8Mask, kSus8Len, kSus8Seed);
    checkSus(kSus9Data, kSus9Mask, kSus9Len, kSus9Seed);
#endif
}

void checkTracerPid(uint8_t& guard) {
#if DEEPLY_RELEASE_MODE
    std::string statusPath = decodeObf(kStatPathData, kStatPathMask, kStatPathLen, kStatPathSeed);
    std::string status;
    if (!readSmallFile(statusPath, status, 16384)) return;
    std::string tok = decodeObf(kTracerTokData, kTracerTokMask, kTracerTokLen, kTracerTokSeed);
    size_t pos = status.find(tok);
    if (pos != std::string::npos) {
        pos += tok.size();
        while (pos < status.size() && (status[pos] == ' ' || status[pos] == '\t')) ++pos;
        int pid = std::atoi(status.c_str() + pos);
        if (pid != 0) {
            guard |= 0x08;
        }
    }
#else
    (void)guard;
#endif
}

jbyteArray JNICALL nativeUnseal(JNIEnv* env, jclass /*cls*/, jobject context, jint kind, jbyteArray dataArr) {
    if (!context || !dataArr) return nullptr;

    const jsize dataLen = env->GetArrayLength(dataArr);
    if (dataLen < 36) return nullptr;

    jbyte* rawPtr = env->GetByteArrayElements(dataArr, nullptr);
    if (!rawPtr) return nullptr;
    const auto* bytes = reinterpret_cast<const uint8_t*>(rawPtr);

    if (bytes[0] != 0x44 || bytes[1] != 0x50 || bytes[2] != 0x4B || bytes[3] != 0x31 ||
        bytes[4] != static_cast<uint8_t>(kind & 0xff)) {
        env->ReleaseByteArrayElements(dataArr, rawPtr, JNI_ABORT);
        return nullptr;
    }

    uint8_t guard = 0;
    const std::string expectedPkg = decodeObf(kPkgData, kPkgMask, kPkgLen, kPkgSeed);

    std::string javaPkg, sourceDir;
    if (!getJavaPkgAndSourceDir(env, context, javaPkg, sourceDir) || javaPkg != expectedPkg) {
        guard |= 0x01;
    }

    std::string cmdPath = decodeObf(kCmdPathData, kCmdPathMask, kCmdPathLen, kCmdPathSeed);
    std::string cmdline;
    if (readSmallFile(cmdPath, cmdline, 512)) {
        size_t nul = cmdline.find('\0');
        if (nul != std::string::npos) cmdline.resize(nul);
        if (cmdline != expectedPkg) {
            guard |= 0x01;
        }
    } else {
        guard |= 0x01;
    }

    std::string mapsPath = decodeObf(kMapsPathData, kMapsPathMask, kMapsPathLen, kMapsPathSeed);
    std::string maps;
    std::string mappedApk;
    if (readSmallFile(mapsPath, maps, 512 * 1024)) {
        checkSuspiciousMaps(maps, expectedPkg, sourceDir, mappedApk, guard);
    }

    checkTracerPid(guard);

    uint8_t diskCert[32] = {0};
    const std::string apkPath = !mappedApk.empty() ? mappedApk : sourceDir;
    if (apkPath.empty() || !extractApkV2CertSha256(apkPath, diskCert)) {
        guard |= 0x10;
    }

    uint8_t pmsCert[32] = {0};
    if (!getPmsCertSha256(env, context, expectedPkg, pmsCert) ||
        std::memcmp(diskCert, pmsCert, 32) != 0) {
        guard |= 0x20;
    }

    uint8_t salt32[32];
    reconstructSalt(salt32);

    Sha256 masterHash;
    masterHash.init();
    masterHash.update(diskCert, 32);
    masterHash.update(pmsCert, 32);
    masterHash.update(reinterpret_cast<const uint8_t*>(expectedPkg.data()), expectedPkg.size());
    masterHash.update(salt32, 32);
    masterHash.update(&guard, 1);
    uint8_t kMaster[32];
    masterHash.finish(kMaster);

    std::string domain = decodeObf(kDomData, kDomMask, kDomLen, kDomSeed);
    uint8_t kindByte = static_cast<uint8_t>(kind & 0xff);
    Sha256 subHash;
    subHash.init();
    subHash.update(kMaster, 32);
    subHash.update(&kindByte, 1);
    subHash.update(reinterpret_cast<const uint8_t*>(domain.data()), domain.size());
    uint8_t kSub[32];
    subHash.finish(kSub);

    secureWipe(salt32, sizeof(salt32));
    secureWipe(kMaster, sizeof(kMaster));
    secureWipe(&masterHash, sizeof(masterHash));
    secureWipe(&subHash, sizeof(subHash));
    secureWipe(diskCert, sizeof(diskCert));
    secureWipe(pmsCert, sizeof(pmsCert));

    const size_t ctLen = static_cast<size_t>(dataLen) - 36;
    const uint8_t* aad = bytes;
    const uint8_t* nonce = bytes + 8;
    const uint8_t* ct = bytes + 20;
    const uint8_t* tag = bytes + 20 + ctLen;

    std::vector<uint8_t> plain(ctLen);
    bool ok = chacha20Poly1305Decrypt(kSub, nonce, aad, 20, ct, ctLen, tag, plain.data());

    secureWipe(kSub, sizeof(kSub));
    env->ReleaseByteArrayElements(dataArr, rawPtr, JNI_ABORT);

    if (!ok) {
        secureWipe(plain.data(), plain.size());
        return nullptr;
    }

    jbyteArray outArr = env->NewByteArray(static_cast<jsize>(ctLen));
    if (outArr && ctLen > 0) {
        env->SetByteArrayRegion(outArr, 0, static_cast<jsize>(ctLen),
                                reinterpret_cast<const jbyte*>(plain.data()));
    }
    secureWipe(plain.data(), plain.size());
    return outArr;
}

} // namespace

extern "C" JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM* vm, void* /*reserved*/) {
    JNIEnv* env = nullptr;
    if (vm->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6) != JNI_OK || !env) {
        return JNI_ERR;
    }

    std::string clsName = decodeObf(kClsData, kClsMask, kClsLen, kClsSeed);
    std::string mtdName = decodeObf(kMtdData, kMtdMask, kMtdLen, kMtdSeed);
    std::string sigName = decodeObf(kSigData, kSigMask, kSigLen, kSigSeed);

    jclass cls = env->FindClass(clsName.c_str());
    if (!cls) {
        clearJniException(env);
        return JNI_ERR;
    }

    JNINativeMethod method{
        mtdName.c_str(),
        sigName.c_str(),
        reinterpret_cast<void*>(nativeUnseal)
    };
    jint rc = env->RegisterNatives(cls, &method, 1);
    env->DeleteLocalRef(cls);
    return (rc == JNI_OK) ? JNI_VERSION_1_6 : JNI_ERR;
}
