#ifndef VIDEO_DENOISE_H
#define VIDEO_DENOISE_H

#include <stdint.h>

typedef enum { DENOISE_RESET, DENOISE_WARMUP, DENOISE_TRACK } denoise_mode_t;

// 每个像素的历史保留 RGB 三个通道, 每个通道有 5 位小数.
int denoise_sample_changed(uint32_t history, uint8_t current);
int denoise_scene_cut(const uint32_t* history, const uint8_t* src, unsigned width, unsigned height);

// 输入和输出各为一整行, 不重叠. 首帧或切镜使用 RESET.
void denoise_row(uint32_t* history, const uint8_t* src, uint8_t* dst,
                 unsigned width, denoise_mode_t mode);

#endif
