#include "video.h"

#define VIDEO_BASE 0x30000000u
#define VIDEO_REG_ID 0x00
#define VIDEO_REG_STATUS 0x04
#define VIDEO_REG_COMMIT 0x08
#define VIDEO_REG_CTRL 0x0c
#define VIDEO_REG_FB0_BASE 0x10
#define VIDEO_REG_FB1_BASE 0x14
#define VIDEO_REG_FRAME_COUNT 0x1c

#define VIDEO_STATUS_PENDING (1u << 2)
#define VIDEO_STATUS_ACTIVE (1u << 3)
#define VIDEO_CTRL_ENABLE (1u << 0)
#define VIDEO_CTRL_TEST_MODE (1u << 1)

static video_source_t source;
static uint32_t ticket, next_index, shown_at;
static const uint8_t* front;
static const uint8_t* queued;
static int initialized, working, shown_at_valid;
static uint32_t previous_active;
static int queued_current;

static inline uint32_t video_read(uint32_t reg) {
    return *(volatile uint32_t*)(uintptr_t)(VIDEO_BASE + reg);
}

static inline void video_write(uint32_t reg, uint32_t value) {
    *(volatile uint32_t*)(uintptr_t)(VIDEO_BASE + reg) = value;
}

// DMA 使用连续物理 SRAM, 一次取 4 个像素.
static int frames_fit(const uint8_t* pixels, uint32_t count) {
    uintptr_t addr = (uintptr_t)pixels;
    return !(addr & 3u) && addr >= 0x80000000u && addr < 0x80800000u &&
           count <= (0x80800000u - addr) / VIDEO_FRAME_BYTES;
}

int video_init(void) {
    if (initialized) {
        return 1;
    }
    if (video_read(VIDEO_REG_ID) != 0x56494431u) {
        return 0;
    }
    video_write(VIDEO_REG_CTRL, VIDEO_CTRL_TEST_MODE);
    initialized = 1;
    return 1;
}

int video_select(const video_source_t* src) {
    if (!initialized || !src || !src->count || !src->refreshes) {
        return 0;
    }
    if (src->frames && !frames_fit(src->frames, src->count)) {
        return 0;
    }
    source = *src;
    next_index = 0;
    working = 0;
    shown_at_valid = 0;
    queued_current = 0;
    ticket++;
    return 1;
}

static uint32_t video_update(void) {
    // 末帧翻页完成后停止读取 STATUS.
    if (!queued && next_index == source.count) {
        return 0;
    }
    uint32_t status = video_read(VIDEO_REG_STATUS);
    if (queued) {
        if ((status & VIDEO_STATUS_ACTIVE) != previous_active) {
            front = queued;
            queued = 0;
            if (queued_current) {
                shown_at = video_read(VIDEO_REG_FRAME_COUNT);
                shown_at_valid = 1;
            }
        } else if (!(status & VIDEO_STATUS_PENDING)) {
            // COMMIT 和消隐起点同拍时请求会被清掉, 仍属当前素材才重发.
            if (queued_current) {
                video_write(VIDEO_REG_COMMIT, 1);
            } else {
                queued = 0;
            }
        }
    }
    return status;
}

int video_next(video_frame_t* frame) {
    if (!initialized || !frame) {
        return 0;
    }
    uint32_t status = video_update();
    if (working || queued || (status & VIDEO_STATUS_PENDING) || next_index == source.count) {
        return 0;
    }
    // 提交后在下一次消隐翻页, 因此提前一个刷新周期准备.
    if (shown_at_valid && video_read(VIDEO_REG_FRAME_COUNT) - shown_at < source.refreshes - 1) {
        return 0;
    }
    working = 1;
    frame->ticket = ticket;
    frame->index = next_index;
    frame->pixels = source.frames ? source.frames + next_index * VIDEO_FRAME_BYTES : 0;
    return 1;
}

int video_present(const video_frame_t* frame, const uint8_t* pixels) {
    if (!frame || !working || frame->ticket != ticket || frame->index != next_index ||
        !frames_fit(pixels, 1)) {
        return 0;
    }

    __asm__ volatile("fence" ::: "memory");
    if (!front) {
        // 首帧先准备好两个槽, 等扫描器在消隐起点取到新基址再退出测试图.
        video_write(VIDEO_REG_FB0_BASE, (uintptr_t)pixels);
        video_write(VIDEO_REG_FB1_BASE, (uintptr_t)pixels);
        video_write(VIDEO_REG_CTRL, VIDEO_CTRL_ENABLE | VIDEO_CTRL_TEST_MODE);
        uint32_t start = video_read(VIDEO_REG_FRAME_COUNT);
        do {
            shown_at = video_read(VIDEO_REG_FRAME_COUNT);
        } while (shown_at == start);
        video_write(VIDEO_REG_CTRL, VIDEO_CTRL_ENABLE);
        front = pixels;
        shown_at_valid = 1;
    } else {
        previous_active = video_read(VIDEO_REG_STATUS) & VIDEO_STATUS_ACTIVE;
        video_write(previous_active ? VIDEO_REG_FB0_BASE : VIDEO_REG_FB1_BASE, (uintptr_t)pixels);
        video_write(VIDEO_REG_COMMIT, 1);
        queued = pixels;
        queued_current = 1;
    }
    working = 0;
    ticket++;
    next_index++;
    if (next_index == source.count && source.loop && source.count > 1) {
        next_index = 0;
    }
    return 1;
}

int video_poll(void) {
    video_frame_t frame;
    if (!source.frames) {
        if (initialized) {
            video_update();
        }
        return 0;
    }
    return video_next(&frame) && video_present(&frame, frame.pixels);
}

static int overlaps(const uint8_t* pixels, const uint8_t* fb) {
    uintptr_t a = (uintptr_t)pixels, b = (uintptr_t)fb;
    return fb && (a >= b ? a - b : b - a) < VIDEO_FRAME_BYTES;
}

int video_in_use(const uint8_t* pixels) {
    if (!initialized || !pixels) {
        return 0;
    }
    video_update();
    return overlaps(pixels, front) || overlaps(pixels, queued);
}
