#include "video.h"
#include "denoise.h"

#define UART_DATA (*(volatile uint8_t*)0x10000000u)
#define UART_STATUS (*(volatile uint8_t*)0x10000005u)
#define MTIME_LO (*(volatile uint32_t*)0x0200bff8u)
#define FRAME_TICKS (10000000u / 6)
#define EXTRAM ((const uint8_t*)0x80400000u)
#define CLIP_FOOTER ((const volatile uint32_t*)0x807ffff0u)
#define CLIP_MAGIC 0x31534e44u

typedef struct {
    const uint8_t* pixels;
    unsigned width, height, count, scale;
} clip_t;

// 默认布局沿用队友播放器的图片和两段视频.
static const clip_t legacy[] = {
    {EXTRAM, 800, 600, 1, 1},
    {EXTRAM + 0x80000, 800, 600, 3, 1},
    {EXTRAM + 0x200000, 800, 600, 3, 1},
};
static clip_t packed;
static const clip_t* clip;
static uint32_t history[VIDEO_FRAME_BYTES];
static uint32_t buffers[2][VIDEO_FRAME_BYTES / 4];
static uint8_t row_pixels[VIDEO_WIDTH];
static video_frame_t frame;
static denoise_mode_t mode;
static const uint8_t* input;
static uint8_t* output;
static unsigned row, selected;
static int enabled, processing, paced;
static uint32_t last_present;

static int read_clip(void) {
    if (CLIP_FOOTER[0] != CLIP_MAGIC) return 0;
    unsigned w = CLIP_FOOTER[1], h = CLIP_FOOTER[2], count = CLIP_FOOTER[3];
    unsigned scale;
    if (w == 800 && h == 600) scale = 1;
    else if (w == 200 && h == 150) scale = 4;
    else if (w == 100 && h == 75) scale = 8;
    else return -1;
    if (!count || count > (0x400000u - 16) / (w * h)) return -1;
    packed = (clip_t){EXTRAM, w, h, count, scale};
    return 1;
}

static void select_clip(unsigned index, int denoise) {
    const clip_t* next = packed.count ? &packed : &legacy[index];
    video_source_t src = {0, next->count, (denoise || next->scale > 1) ? 1u : 12u, 1};
    if (video_select(&src)) {
        clip = next;
        selected = index;
        enabled = denoise;
        processing = 0;
        paced = 0;
    }
}

static void start_frame(void) {
    if (!video_next(&frame)) return;
    input = clip->pixels + frame.index * (clip->width * clip->height);
    if (!enabled && clip->scale == 1) {
        video_present(&frame, input);
        return;
    }
    // 领帧成功时上一笔翻页已完成, 两个独立的缓冲至少有一个空闲.
    output = (uint8_t*)buffers[0];
    if (video_in_use(output)) output = (uint8_t*)buffers[1];
    if (enabled) {
        if (!frame.index || denoise_scene_cut(history, input, clip->width, clip->height))
            mode = DENOISE_RESET;
        else
            mode = mode == DENOISE_RESET ? DENOISE_WARMUP : DENOISE_TRACK;
    }
    row = 0;
    processing = 1;
}

static void enlarge_row(uint32_t* dst, const uint8_t* pixels, unsigned width, unsigned scale) {
    for (unsigned x = 0; x < width; ++x) {
        uint32_t pair = pixels[x] | ((uint32_t)pixels[x] << 8);
        uint32_t word = pair | (pair << 16);
        *dst++ = word;
        if (scale == 8) *dst++ = word;
    }
    // 首行已按整字展开, 其余显示行直接复制.
    const uint32_t* first = dst - VIDEO_WIDTH / 4;
    for (unsigned y = 1; y < scale; ++y) {
        for (unsigned x = 0; x < VIDEO_WIDTH / 4; x += 4) {
            dst[x] = first[x];
            dst[x + 1] = first[x + 1];
            dst[x + 2] = first[x + 2];
            dst[x + 3] = first[x + 3];
        }
        dst += VIDEO_WIDTH / 4;
    }
}

static void process_row(void) {
    unsigned offset = row * clip->width;
    const uint8_t* pixels = input + offset;
    uint8_t* dst = output + row * clip->scale * VIDEO_WIDTH;
    if (enabled) {
        uint8_t* result = clip->scale == 1 ? dst : row_pixels;
        denoise_row(history + offset, pixels, result, clip->width, mode);
        pixels = result;
    }
    if (clip->scale > 1) enlarge_row((uint32_t*)dst, pixels, clip->width, clip->scale);
    ++row;
}

int main(void) {
    int has_clip = read_clip();
    if (has_clip < 0 || !video_init()) return 1;
    select_clip(0, has_clip);
    for (;;) {
        if (UART_STATUS & 1) {
            int key = UART_DATA;
            if (key == 'n') select_clip(selected, !enabled);
            else if (key == '1' || (!packed.count && (key == '2' || key == '3')))
                select_clip((unsigned)(key - '1'), enabled);
        }
        if (!processing) start_frame();
        if (!processing) continue;
        if (row < clip->height) process_row();
        if (row == clip->height) {
            // 计算和显示间隔重叠. 慢帧一完成就提交, 保持输入顺序.
            if (paced && MTIME_LO - last_present < FRAME_TICKS) continue;
            video_present(&frame, output);
            last_present = MTIME_LO;
            paced = 1;
            processing = 0;
        }
    }
}
