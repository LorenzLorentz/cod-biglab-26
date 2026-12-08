#include "denoise.h"
#include "../npu/npu.h"

enum { TILE = NPU_M_TILE_MAX, MOTION_LIMIT = 48, CUT_LIMIT = 80 };

// A 的一行对应一个像素, 依次放入当前像素, 右邻和历史的 RGB.
// B 的前三列分别计算 RGB 的加权和, 第四列补零以适配阵列.
#define RGB_WEIGHTS(w) {w, 0, 0, 0}, {0, w, 0, 0}, {0, 0, w, 0}, {0, 0, 0, 0}
static const int8_t weights[][12][4] __attribute__((aligned(4))) = {
    {RGB_WEIGHTS(1), RGB_WEIGHTS(1), RGB_WEIGHTS(0)},
    {RGB_WEIGHTS(1), RGB_WEIGHTS(1), RGB_WEIGHTS(2)},
    {RGB_WEIGHTS(1), RGB_WEIGHTS(1), RGB_WEIGHTS(6)},
};
static uint32_t inputs[TILE][3];
static int32_t sums[TILE][4];

static uint32_t expand(uint8_t p) {
    return (p & 0xe0u) | ((uint32_t)(p & 0x1cu) << 11) | ((uint32_t)(p & 3u) << 21);
}

static int close_channel(uint32_t a, uint32_t b, unsigned limit) {
    return (uint8_t)a + limit - (uint8_t)b <= 2u * limit;
}

static int similar(uint32_t a, uint32_t b, unsigned limit) {
    return close_channel(a, b, limit) && close_channel(a >> 8, b >> 8, limit) &&
           close_channel(a >> 16, b >> 16, limit);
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

void denoise_row(uint32_t* history, const uint8_t* src, uint8_t* dst,
                 unsigned width, denoise_mode_t mode) {
    unsigned shift = 1 + (unsigned)mode;
    int bias = (128 << shift) + (1 << (shift - 1));
    for (unsigned x = 0; x < width; x += TILE) {
        unsigned count = width - x < TILE ? width - x : TILE;
        unsigned rows = (count + 3u) & ~3u;
        for (unsigned i = 0; i < count; ++i) {
            unsigned at = x + i;
            uint32_t cur = expand(src[at]);
            uint32_t near = at + 1 < width ? expand(src[at + 1]) : cur;
            uint32_t prev = mode == DENOISE_RESET ? cur : history[at];
            if (!similar(cur, near, MOTION_LIMIT)) near = cur;
            if (!similar(cur, prev, MOTION_LIMIT)) near = prev = cur;
            // 通道减 128 后用有符号 INT8 送入阵列, 回写时统一补回偏置.
            inputs[i][0] = cur ^ 0x00808080u;
            inputs[i][1] = near ^ 0x00808080u;
            inputs[i][2] = prev ^ 0x00808080u;
        }
        // 补齐的行只参与本行矩阵乘, 不读取源图也不写回历史.
        npu_matmul_best((const int8_t*)inputs, &weights[mode][0][0], &sums[0][0], rows, 4, 12);
        for (unsigned i = 0; i < count; ++i) {
            unsigned r = (sums[i][0] + bias) >> shift;
            unsigned g = (sums[i][1] + bias) >> shift;
            unsigned b = (sums[i][2] + bias) >> shift;
            history[x + i] = r | (g << 8) | (b << 16);
            dst[x + i] = ((r + 16) & 0xe0u) | (((g + 16) >> 3) & 0x1cu) | ((b + 16) >> 5);
        }
    }
}
