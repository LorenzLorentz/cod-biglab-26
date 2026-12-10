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
static const uint8_t* ref;
static uint8_t* output;
static unsigned row, selected;
static unsigned layout;              // 0 = 左右对比, 1 = 全屏降噪, 2 = 全屏原片
static int split_ok;
static int enabled, live_filter, processing, paced;
static uint32_t next_present;
static const uint8_t* display_pixels;

static void draw_text(uint8_t* buf, unsigned x, unsigned y, const char* text, unsigned scale);
static void clear_bars(uint8_t* buf);
static void compose_split_row(uint8_t* buf, unsigned row, const uint8_t* den, const uint8_t* orig);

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
        for (unsigned row = 0; row < packed.height; ++row)
            denoise_row(history + row * packed.width, src, packed.width, packed.height, row,
                        dst + row * packed.width, previous);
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
    if (layout == 0 && split_ok) {
        unsigned bytes = clip->width * clip->height;
        input = clip->pixels + frame.index * bytes;
        ref = stored_frames ? stored_frames + frame.index * bytes : 0;
        // 领帧成功时上一笔翻页已完成, 两个独立的缓冲至少有一个空闲.
        output = (uint8_t*)buffers[0];
        if (video_in_use(output)) output = (uint8_t*)buffers[1];
        display_pixels = output;
        clear_bars(output);
        draw_text(output, 16, 40, "DENOISED", 3);
        draw_text(output, 416, 40, "ORIGINAL", 3);
        if (!stored_frames) mode = frame_mode(clip, input, frame.index, mode);
        row = 0;
        processing = 1;
        return;
    }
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

// 5x7 点阵, 每行低 5 位从高到低对应从左到右.
static const uint8_t font_D[7] = {0x1E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x1E};
static const uint8_t font_E[7] = {0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F};
static const uint8_t font_N[7] = {0x11, 0x19, 0x15, 0x13, 0x11, 0x11, 0x11};
static const uint8_t font_O[7] = {0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E};
static const uint8_t font_I[7] = {0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x1F};
static const uint8_t font_S[7] = {0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E};
static const uint8_t font_R[7] = {0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11};
static const uint8_t font_G[7] = {0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0E};
static const uint8_t font_A[7] = {0x0E, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11};
static const uint8_t font_L[7] = {0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F};

static const uint8_t* glyph(char c) {
    switch (c) {
    case 'D': return font_D;
    case 'E': return font_E;
    case 'N': return font_N;
    case 'O': return font_O;
    case 'I': return font_I;
    case 'S': return font_S;
    case 'R': return font_R;
    case 'G': return font_G;
    case 'A': return font_A;
    case 'L': return font_L;
    default: return 0;
    }
}

static void draw_text(uint8_t* buf, unsigned x, unsigned y, const char* text, unsigned scale) {
    for (; *text; ++text) {
        const uint8_t* g = glyph(*text);
        if (g) {
            for (unsigned gy = 0; gy < 7; ++gy)
                for (unsigned gx = 0; gx < 5; ++gx)
                    if (g[gy] & (1u << (4 - gx)))
                        for (unsigned dy = 0; dy < scale; ++dy)
                            for (unsigned dx = 0; dx < scale; ++dx)
                                buf[(y + gy * scale + dy) * VIDEO_WIDTH + x + gx * scale + dx] = 0xFF;
        }
        x += 6 * scale;
    }
}

// 上下各 150 行黑边, 只在左右对比模式下使用.
static void clear_bars(uint8_t* buf) {
    uint32_t* top = (uint32_t*)buf;
    for (unsigned i = 0; i < 150 * VIDEO_WIDTH / 4; ++i) top[i] = 0;
    uint32_t* bottom = (uint32_t*)(buf + 450 * VIDEO_WIDTH);
    for (unsigned i = 0; i < 150 * VIDEO_WIDTH / 4; ++i) bottom[i] = 0;
}

// 100x75 -> 两块 400x300 (4x), 左降噪右原片, y 从 150 开始.
static void compose_split_row(uint8_t* buf, unsigned row, const uint8_t* den, const uint8_t* orig) {
    uint32_t* dst = (uint32_t*)(buf + (150 + row * 4) * VIDEO_WIDTH);
    for (unsigned rep = 0; rep < 4; ++rep) {
        for (unsigned x = 0; x < 100; ++x) {
            dst[x] = (uint32_t)den[x] * 0x01010101u;
            dst[100 + x] = (uint32_t)orig[x] * 0x01010101u;
        }
        dst[99] = 0x007F7F7Fu;   // 8 像素分隔线
        dst[100] = 0x007F7F7Fu;
        dst += VIDEO_WIDTH / 4;
    }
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
    if (layout == 0 && split_ok) {
        const uint8_t* orig = input + offset;
        const uint8_t* den = ref ? ref + offset : 0;
        if (!den) {
            denoise_row(history + offset, input, clip->width, clip->height, row, row_pixels, mode);
            den = row_pixels;
        }
        compose_split_row(output, row, den, orig);
        ++row;
        return;
    }
    const uint8_t* pixels = input + offset;
    uint8_t* dst = output + row * clip->scale * VIDEO_WIDTH;
    if (live_filter) {
        uint8_t* result = clip->scale == 1 ? dst : row_pixels;
        denoise_row(history + offset, input, clip->width, clip->height, row, result, mode);
        pixels = result;
    }
    if (clip->scale > 1) enlarge_row((uint32_t*)dst, pixels, clip->width, clip->scale);
    ++row;
}

int main(void) {
    int has_clip = read_clip();
    if (has_clip < 0 || !video_init()) return 1;
    if (stored_frames) prepare_stored_frames();
    split_ok = packed.count && packed.width == 100 && packed.height == 75;
    layout = split_ok ? 0 : 1;
    select_clip(0, split_ok ? 1 : has_clip);
    for (;;) {
        if (UART_STATUS & 1) {
            int key = UART_DATA;
            if (key == 'n') {
                // 对比模式固定, n 不再切换布局, 避免误按后看不到左右对比.
                if (!split_ok) select_clip(selected, !enabled);
            } else if (key == '1' || (!packed.count && (key == '2' || key == '3'))) {
                select_clip((unsigned)(key - '1'), split_ok ? (layout == 1) : enabled);
            }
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
