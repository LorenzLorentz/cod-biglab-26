#ifndef VIDEO_DENOISE_H
#define VIDEO_DENOISE_H

#include <stdint.h>

typedef enum { DENOISE_RESET, DENOISE_WARMUP, DENOISE_TRACK } denoise_mode_t;

// 每个像素的历史保留 RGB 三个通道, 每个通道有 5 位小数.
int denoise_sample_changed(uint32_t history, uint8_t current);
int denoise_scene_cut(const uint32_t* history, const uint8_t* src, unsigned width, unsigned height);

// frame 为整帧起始地址, y 是当前行; history/dst 指向当前行, 均不与 frame 重叠.
// 首帧或切镜使用 RESET. 需要读取上下相邻行, 因此传入整帧和行号.
void denoise_row(uint32_t* history, const uint8_t* frame, unsigned width, unsigned height,
                 unsigned y, uint8_t* dst, denoise_mode_t mode);

#endif
