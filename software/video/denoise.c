#include "denoise.h"
#include "../npu/npu.h"

// NPU 算 (当前 + 空间平均) / 2, CPU 再和历史上取中值.
// 中值会拒绝"上一帧的旧颜色", 运动边缘不会拖尾; 静止区域由空间平均降噪.
enum { TILE = NPU_M_TILE_MAX, CUT_LIMIT = 160, SPATIAL_LIMIT = 96 };

#define RGB_WEIGHTS(w) {w, 0, 0, 0}, {0, w, 0, 0}, {0, 0, w, 0}, {0, 0, 0, 0}
static const int8_t weights[12][4] __attribute__((aligned(4))) = {
    RGB_WEIGHTS(1), RGB_WEIGHTS(1), RGB_WEIGHTS(0),
};
static uint32_t inputs[TILE][3];
static int32_t sums[TILE][4];
static uint8_t near_channels[TILE][3];

static inline __attribute__((always_inline)) uint32_t expand(uint8_t p) {
    return (p & 0xe0u) | ((uint32_t)(p & 0x1cu) << 11) | ((uint32_t)(p & 3u) << 21);
}

static inline __attribute__((always_inline)) unsigned red(uint8_t p) { return p & 0xe0u; }
static inline __attribute__((always_inline)) unsigned green(uint8_t p) { return (p & 0x1cu) << 3; }
static inline __attribute__((always_inline)) unsigned blue(uint8_t p) { return (p & 3u) << 5; }

static inline __attribute__((always_inline)) int close_channel(uint32_t a, uint32_t b, unsigned limit) {
    return (uint8_t)a + limit - (uint8_t)b <= 2u * limit;
}

static inline __attribute__((always_inline)) int similar(uint32_t a, uint32_t b, unsigned limit) {
    return close_channel(a, b, limit) && close_channel(a >> 8, b >> 8, limit) &&
           close_channel(a >> 16, b >> 16, limit);
}

static inline __attribute__((always_inline)) unsigned median3(unsigned a, unsigned b, unsigned c) {
    unsigned lo = a < b ? (a < c ? a : c) : (b < c ? b : c);
    unsigned hi = a > b ? (a > c ? a : c) : (b > c ? b : c);
    return a + b + c - lo - hi;
}

int denoise_sample_changed(uint32_t history, uint8_t current) {
    return !similar(history, expand(current), CUT_LIMIT);
}

int denoise_scene_cut(const uint32_t* history, const uint8_t* src, unsigned width, unsigned height) {
    unsigned changed = 0, samples = 0;
    for (unsigned y = 0; y < height; y += 16) {
        for (unsigned x = 0; x < width; x += 16) {
            changed += denoise_sample_changed(history[y * width + x], src[y * width + x]);
            ++samples;
        }
    }
    return changed > samples / 2;
}

void denoise_row(uint32_t* history, const uint8_t* frame, unsigned width, unsigned height,
                 unsigned y, uint8_t* dst, denoise_mode_t mode) {
    const unsigned shift = 1;
    const int bias = (128 << shift) + (1 << (shift - 1));
    const uint8_t* row = frame + y * width;
    const uint8_t* above = y > 0 ? row - width : row;
    const uint8_t* below = y + 1 < height ? row + width : row;
    for (unsigned x0 = 0; x0 < width; x0 += TILE) {
        unsigned count = width - x0 < TILE ? width - x0 : TILE;
        unsigned rows = (count + 3u) & ~3u;
        for (unsigned i = 0; i < count; ++i) {
            unsigned at = x0 + i;
            unsigned left = at > 0 ? at - 1 : at;
            unsigned right = at + 1 < width ? at + 1 : at;
            uint8_t p = row[at];
            uint8_t l = row[left];
            uint8_t r = row[right];
            uint8_t u = above[at];
            uint8_t d = below[at];

            // 只平均与当前像素相近的邻居, 避免跨边缘把颜色抹出去.
            unsigned pr = red(p), pg = green(p), pb = blue(p);
            unsigned sr = pr, sg = pg, sb = pb, cnt = 1;
            uint8_t neighbours[4] = {l, r, u, d};
            for (unsigned k = 0; k < 4; ++k) {
                unsigned qr = red(neighbours[k]), qg = green(neighbours[k]), qb = blue(neighbours[k]);
                unsigned dr = qr > pr ? qr - pr : pr - qr;
                unsigned dg = qg > pg ? qg - pg : pg - qg;
                unsigned db = qb > pb ? qb - pb : pb - qb;
                if (dr <= SPATIAL_LIMIT && dg <= SPATIAL_LIMIT && db <= SPATIAL_LIMIT) {
                    sr += qr;
                    sg += qg;
                    sb += qb;
                    ++cnt;
                }
            }
            unsigned nr = sr / cnt, ng = sg / cnt, nb = sb / cnt;
            near_channels[i][0] = nr;
            near_channels[i][1] = ng;
            near_channels[i][2] = nb;

            uint32_t cur = expand(p);
            uint32_t near = nr | (ng << 8) | (nb << 16);
            inputs[i][0] = cur ^ 0x00808080u;
            inputs[i][1] = near ^ 0x00808080u;
            inputs[i][2] = cur ^ 0x00808080u;
        }
        npu_matmul_best((const int8_t*)inputs, &weights[0][0], &sums[0][0], rows, 4, 12);
        for (unsigned i = 0; i < count; ++i) {
            unsigned sr = (sums[i][0] + bias) >> shift;
            unsigned sg = (sums[i][1] + bias) >> shift;
            unsigned sb = (sums[i][2] + bias) >> shift;
            unsigned r = sr, g = sg, b = sb;
            if (mode != DENOISE_RESET) {
                uint32_t h = history[x0 + i];
                r = median3(h & 0xffu, near_channels[i][0], sr);
                g = median3((h >> 8) & 0xffu, near_channels[i][1], sg);
                b = median3((h >> 16) & 0xffu, near_channels[i][2], sb);
            }
            history[x0 + i] = r | (g << 8) | (b << 16);
            dst[x0 + i] = ((r + 16) & 0xe0u) | (((g + 16) >> 3) & 0x1cu) | ((b + 16) >> 5);
        }
    }
}
