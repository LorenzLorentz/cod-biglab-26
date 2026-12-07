#ifndef VIDEO_H
#define VIDEO_H

#include <stdint.h>

#define VIDEO_WIDTH 800
#define VIDEO_HEIGHT 600
#define VIDEO_FRAME_BYTES (VIDEO_WIDTH * VIDEO_HEIGHT)

// frames 为连续的 RGB332 帧, 由应用逐帧提供时填 0.
typedef struct {
    const uint8_t* frames;
    uint32_t count;
    uint32_t refreshes; // 每帧至少显示几个屏幕刷新周期
    int loop;
} video_source_t;

typedef struct {
    uint32_t ticket;
    uint32_t index;
    const uint8_t* pixels;
} video_frame_t;

// 单个显示设备, 由前台循环调用. 成功返回 1.
int video_init(void);
int video_select(const video_source_t* src);

// 原始素材直接播放. 每轮调用, 提交了一帧时返回 1.
int video_poll(void);

// 领取当前素材的一帧, 处理完成后用原 frame 提交 RGB332 输出.
int video_next(video_frame_t* frame);
int video_present(const video_frame_t* frame, const uint8_t* pixels); // 切换素材后提交旧帧返回 0
int video_in_use(const uint8_t* pixels); // 显示端仍占用该帧的 SRAM 区间

#endif
