#include "denoise.h"

// RGB332 的每个通道额外保留 5 位小数. 相差超过 1.5 个色阶时立即跟随输入.
enum { FRAC_BITS = 5, ONE = 1 << FRAC_BITS, MOTION_LIMIT = ONE + ONE / 2 };

static denoise_pixel_t unpack(uint8_t pixel) {
    denoise_pixel_t c = {
        (pixel >> 5) * ONE,
        ((pixel >> 2) & 7) * ONE,
        (pixel & 3) * ONE,
    };
    return c;
}

static int close_channel(int a, int b) {
    return a - b >= -MOTION_LIMIT && a - b <= MOTION_LIMIT;
}

static int similar(denoise_pixel_t a, denoise_pixel_t b) {
    return close_channel(a.r, b.r) && close_channel(a.g, b.g) && close_channel(a.b, b.b);
}

static uint8_t blend(unsigned history, unsigned sample, unsigned shift) {
    unsigned weight = 1u << shift;
    return ((history << shift) - history + sample + weight / 2) >> shift;
}

static uint8_t quantize(int channel) {
    return (channel + ONE / 2) >> FRAC_BITS;
}

void denoise_span(denoise_pixel_t* history, const uint8_t* src, uint8_t* dst,
                  unsigned count, denoise_mode_t mode) {
    if (mode == DENOISE_RESET) {
        for (unsigned i = 0; i < count; ++i)
            history[i] = unpack(src[i]);
        if (dst) {
            for (unsigned i = 0; i < count; ++i)
                dst[i] = src[i];
        }
        return;
    }
    unsigned shift = mode == DENOISE_WARMUP ? 1 : 2;
    for (unsigned i = 0; i < count; ++i) {
        uint8_t pixel = src[i];
        denoise_pixel_t c = unpack(pixel);
        if (similar(history[i], c)) {
            c.r = blend(history[i].r, c.r, shift);
            c.g = blend(history[i].g, c.g, shift);
            c.b = blend(history[i].b, c.b, shift);
            pixel = (quantize(c.r) << 5) | (quantize(c.g) << 2) | quantize(c.b);
        }
        history[i] = c;
        dst[i] = pixel;
    }
}

int denoise_scene_cut(const uint8_t* prev, const uint8_t* curr, unsigned width, unsigned height) {
    unsigned changed = 0, samples = 0;
    for (unsigned y = 0; y < height; y += 16) {
        for (unsigned x = 0; x < width; x += 16) {
            changed += !similar(unpack(prev[y * width + x]), unpack(curr[y * width + x]));
            ++samples;
        }
    }
    return changed > samples / 2;
}
