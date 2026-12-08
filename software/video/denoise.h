#ifndef VIDEO_DENOISE_H
#define VIDEO_DENOISE_H

#include <stdint.h>

typedef struct {
    uint8_t r, g, b;
} denoise_pixel_t;

typedef enum { DENOISE_RESET, DENOISE_WARMUP, DENOISE_TRACK } denoise_mode_t;

// 首帧和切镜帧用 RESET, 随后一帧用 WARMUP, 其余用 TRACK.
// dst 可与 src 相同. RESET 时可传空 dst, 单独初始化历史.
void denoise_span(denoise_pixel_t* history, const uint8_t* src, uint8_t* dst,
                  unsigned count, denoise_mode_t mode);

int denoise_scene_cut(const uint8_t* prev, const uint8_t* curr, unsigned width, unsigned height);

#endif
