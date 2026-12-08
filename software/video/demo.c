#include "video.h"
#include "denoise.h"

#define UART_DATA (*(volatile uint8_t*)0x10000000u)
#define UART_STATUS (*(volatile uint8_t*)0x10000005u)
#define MTIME_LO (*(volatile uint32_t*)0x0200bff8u)
#define FRAME_TICKS (10000000u / 6)
#define EXTRAM ((const uint8_t*)0x80400000u)
#define CLIP_FOOTER ((const volatile uint32_t*)0x807ffff0u)
#define CLIP_MAGIC 0x31534e44u
#define STORED_CLIP_MAGIC 0x32534e44u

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
static uint8_t* stored_frames;
static const uint32_t* durations;
static const clip_t* clip;
static uint32_t history[VIDEO_FRAME_BYTES];
static uint32_t buffers[2][VIDEO_FRAME_BYTES / 4];
static uint8_t row_pixels[VIDEO_WIDTH];
static video_frame_t frame;
static denoise_mode_t mode;
static const uint8_t* input;
static uint8_t* output;
static unsigned row, selected;
static int enabled, live_filter, processing, paced;
static uint32_t next_present;
static const uint8_t* display_pixels;

static int read_clip(void) {
    uint32_t magic = CLIP_FOOTER[0];
    if (magic != CLIP_MAGIC && magic != STORED_CLIP_MAGIC) return 0;
    unsigned w = CLIP_FOOTER[1], h = CLIP_FOOTER[2], count = CLIP_FOOTER[3];
    unsigned scale;
    if (w == 800 && h == 600) scale = 1;
    else if (w == 400 && h == 300 && magic == STORED_CLIP_MAGIC) scale = 2;
    else if (w == 200 && h == 150) scale = 4;
    else if (w == 100 && h == 75) scale = 8;
    else return -1;
    unsigned bytes = w * h;
    unsigned per_frame = magic == STORED_CLIP_MAGIC ? 2 * bytes + sizeof(uint32_t) : bytes;
    if (!count || count > (0x400000u - 16) / per_frame) return -1;
    if (magic == STORED_CLIP_MAGIC) {
        stored_frames = (uint8_t*)EXTRAM + count * bytes;
        durations = (const uint32_t*)(stored_frames + count * bytes);
        for (unsigned i = 0; i < count; ++i)
            if (!durations[i] || durations[i] > 0x7fffffffu) return -1;
    }
    packed = (clip_t){EXTRAM, w, h, count, scale};
    return 1;
}

static denoise_mode_t frame_mode(const clip_t* src, const uint8_t* pixels, unsigned index,
                                 denoise_mode_t previous) {
    if (!index || denoise_scene_cut(history, pixels, src->width, src->height)) return DENOISE_RESET;
    return previous == DENOISE_RESET ? DENOISE_WARMUP : DENOISE_TRACK;
}

static void prepare_stored_frames(void) {
    unsigned bytes = packed.width * packed.height;
    denoise_mode_t previous = DENOISE_RESET;
    for (unsigned i = 0; i < packed.count; ++i) {
        const uint8_t* src = packed.pixels + i * bytes;
        uint8_t* dst = stored_frames + i * bytes;
        previous = frame_mode(&packed, src, i, previous);
        for (unsigned offset = 0; offset < bytes; offset += packed.width)
            denoise_row(history + offset, src + offset, dst + offset, packed.width, previous);
    }
}

static void select_clip(unsigned index, int denoise) {
    const clip_t* next = packed.count ? &packed : &legacy[index];
    video_source_t src = {0, next->count, (stored_frames || denoise || next->scale > 1) ? 1u : 12u, 1};
    if (video_select(&src)) {
        clip = next;
        selected = index;
        enabled = denoise;
        live_filter = denoise && !stored_frames;
        processing = 0;
        paced = 0;
    }
}

static void start_frame(void) {
    if (!video_next(&frame)) return;
    const uint8_t* source = stored_frames && enabled ? stored_frames : clip->pixels;
    input = source + frame.index * (clip->width * clip->height);
    if (!live_filter && clip->scale == 1) {
        if (!stored_frames) {
            video_present(&frame, input);
            return;
        }
        display_pixels = input;
        row = clip->height;
        processing = 1;
        return;
    }
    // 领帧成功时上一笔翻页已完成, 两个独立的缓冲至少有一个空闲.
    output = (uint8_t*)buffers[0];
    if (video_in_use(output)) output = (uint8_t*)buffers[1];
    display_pixels = output;
    if (live_filter) mode = frame_mode(clip, input, frame.index, mode);
    row = 0;
    processing = 1;
}

static void enlarge_row(uint32_t* dst, const uint8_t* pixels, unsigned width, unsigned scale) {
    if (scale == 2) {
        for (unsigned x = 0; x < width; x += 2) {
            uint32_t pair = pixels[x] | ((uint32_t)pixels[x + 1] << 16);
            *dst++ = pair | (pair << 8);
        }
    } else {
        for (unsigned x = 0; x < width; ++x) {
            uint32_t pair = pixels[x] | ((uint32_t)pixels[x] << 8);
            uint32_t word = pair | (pair << 16);
            *dst++ = word;
            if (scale == 8) *dst++ = word;
        }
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
    if (live_filter) {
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
    if (stored_frames) prepare_stored_frames();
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
            if (paced && (int32_t)(MTIME_LO - next_present) < 0) continue;
            video_present(&frame, display_pixels);
            uint32_t now = MTIME_LO;
            uint32_t ticks = durations ? durations[frame.index] : FRAME_TICKS;
            if (!paced || !durations) next_present = now;
            next_present += ticks;
            if ((int32_t)(now - next_present) >= 0) next_present = now + ticks;
            paced = 1;
            processing = 0;
        }
    }
}
