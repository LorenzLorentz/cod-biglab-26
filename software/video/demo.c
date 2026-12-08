#include "video.h"
#include "denoise.h"

#define UART_BASE 0x10000000ul
#define UART_DATA (UART_BASE + 0x00)
#define UART_STATUS (UART_BASE + 0x05)
#define UART_RX_READY (1u << 0)
#define UART_TX_READY (1u << 5)
#define MTIME_LO 0x0200bff8u

enum { CLIP_FRAMES = 3, CHUNK_PIXELS = 128 };

// ExtRAM 预装一张图片和两段三帧视频, 按 1/2/3 选择.
static const video_source_t sources[] = {
    {(const uint8_t*)0x80400000u, 1, 1, 0},
    {(const uint8_t*)0x80480000u, CLIP_FRAMES, 12, 1},
    {(const uint8_t*)0x80600000u, CLIP_FRAMES, 12, 1},
};

static uint8_t filtered[CLIP_FRAMES - 1][VIDEO_FRAME_BYTES] __attribute__((aligned(4)));
static unsigned selected, prepared_pixels;
static int denoise_enabled;

static void uart_putc(char c) {
    while (!(*(volatile uint8_t*)(uintptr_t)UART_STATUS & UART_TX_READY)) {}
    *(volatile uint8_t*)(uintptr_t)UART_DATA = (uint8_t)c;
}

static void report_time(uint32_t ticks) {
    const char* prefix = "denoise ticks=0x";
    while (*prefix) uart_putc(*prefix++);
    for (int shift = 28; shift >= 0; shift -= 4)
        uart_putc("0123456789abcdef"[(ticks >> shift) & 15]);
    uart_putc('\n');
}

static void select_view(unsigned index, int enabled) {
    if (!video_select(&sources[index])) return;
    if (selected != index || prepared_pixels != VIDEO_FRAME_BYTES)
        prepared_pixels = 0;
    selected = index;
    denoise_enabled = enabled;
}

static void prepare_chunk(void) {
    static denoise_pixel_t history[CHUNK_PIXELS];
    static denoise_mode_t modes[CLIP_FRAMES];
    static uint32_t started;
    const video_source_t* source = &sources[selected];
    if (!denoise_enabled || source->count == 1 || prepared_pixels == VIDEO_FRAME_BYTES) return;

    if (prepared_pixels == 0) {
        for (unsigned i = 0; i < CLIP_FRAMES - 1; ++i)
            if (video_in_use(filtered[i])) return;
        started = *(volatile uint32_t*)(uintptr_t)MTIME_LO;
        modes[0] = DENOISE_RESET;
        for (unsigned i = 1; i < source->count; ++i) {
            const uint8_t* curr = source->frames + i * VIDEO_FRAME_BYTES;
            if (denoise_scene_cut(curr - VIDEO_FRAME_BYTES, curr, VIDEO_WIDTH, VIDEO_HEIGHT))
                modes[i] = DENOISE_RESET;
            else
                modes[i] = modes[i - 1] == DENOISE_RESET ? DENOISE_WARMUP : DENOISE_TRACK;
        }
    }
    unsigned count = VIDEO_FRAME_BYTES - prepared_pixels;
    if (count > CHUNK_PIXELS) count = CHUNK_PIXELS;
    const uint8_t* src = source->frames + prepared_pixels;
    denoise_span(history, src, 0, count, DENOISE_RESET);
    for (unsigned i = 1; i < source->count; ++i) {
        src += VIDEO_FRAME_BYTES;
        denoise_span(history, src, filtered[i - 1] + prepared_pixels, count, modes[i]);
    }
    prepared_pixels += count;
    if (prepared_pixels == VIDEO_FRAME_BYTES) {
        report_time(*(volatile uint32_t*)(uintptr_t)MTIME_LO - started);
        video_select(source);
    }
}

int main(void) {
    if (!video_init() || !video_select(&sources[0])) {
        return 1;
    }
    for (;;) {
        if (*(volatile signed char*)(uintptr_t)UART_STATUS & UART_RX_READY) {
            int key = *(volatile signed char*)(uintptr_t)UART_DATA;
            if (key >= '1' && key <= '3') {
                select_view((unsigned)(key - '1'), denoise_enabled);
            } else if (key == 'n') {
                select_view(selected, !denoise_enabled);
            }
        }
        video_frame_t frame;
        if (video_next(&frame)) {
            const uint8_t* pixels = frame.pixels;
            if (denoise_enabled && prepared_pixels == VIDEO_FRAME_BYTES && frame.index > 0)
                pixels = filtered[frame.index - 1];
            video_present(&frame, pixels);
        }
        prepare_chunk();
    }
}
