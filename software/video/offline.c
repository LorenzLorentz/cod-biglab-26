#include "denoise.h"

#define UART_DATA (*(volatile uint8_t*)0x10000000u)
#define UART_STATUS (*(volatile uint8_t*)0x10000005u)

enum { MAX_PIXELS = 1920 * 1080, MAX_WIDTH = 4096, BASE_HISTORY = 690000 };

typedef struct { uint8_t r, g, b; } history_t;
// 当前帧放在 BaseRAM. 每个历史像素占 3 字节, 超出低地址区的部分放到 ExtRAM.
static uint8_t pixels[MAX_PIXELS];
static history_t low_history[BASE_HISTORY];
static history_t* const high_history = (history_t*)0x80400000u;
static uint32_t row_history[MAX_WIDTH];
static uint8_t result[MAX_WIDTH];

_Static_assert((MAX_PIXELS - BASE_HISTORY) * sizeof(history_t) <= 0x400000, "ExtRAM capacity");

static uint8_t receive(void) {
    while (!(UART_STATUS & 1u)) {}
    return UART_DATA;
}

static void send(uint8_t byte) {
    while (!(UART_STATUS & 0x20u)) {}
    UART_DATA = byte;
}

static uint32_t receive_word(void) {
    uint32_t word = 0;
    for (unsigned shift = 0; shift < 32; shift += 8)
        word |= (uint32_t)receive() << shift;
    return word;
}

static history_t* at(unsigned i) {
    return i < BASE_HISTORY ? &low_history[i] : &high_history[i - BASE_HISTORY];
}

static uint32_t previous(unsigned i) {
    const history_t* p = at(i);
    return p->r | ((uint32_t)p->g << 8) | ((uint32_t)p->b << 16);
}

static int scene_cut(unsigned width, unsigned height) {
    unsigned changes = 0, samples = 0;
    for (unsigned y = 0; y < height; y += 16) {
        for (unsigned x = 0; x < width; x += 16) {
            unsigned i = y * width + x;
            changes += denoise_sample_changed(previous(i), pixels[i]);
            ++samples;
        }
    }
    return changes > samples / 2;
}

static void filter(unsigned width, unsigned height, denoise_mode_t mode) {
    for (unsigned offset = 0; offset < width * height; offset += width) {
        if (mode != DENOISE_RESET) {
            for (unsigned x = 0; x < width; ++x)
                row_history[x] = previous(offset + x);
        }
        denoise_row(row_history, pixels, width, height, offset / width, result, mode);
        for (unsigned x = 0; x < width; ++x) {
            uint32_t h = row_history[x];
            *at(offset + x) = (history_t){h, h >> 8, h >> 16};
            send(result[x]);
        }
    }
}

int main(void) {
    unsigned width = 0, height = 0;
    denoise_mode_t mode = DENOISE_RESET;
    int first = 1;
    for (;;) {
        uint8_t cmd = receive();
        // D 建立新的历史, F 收发一整帧, E 结束本次视频.
        if (cmd == 'D') {
            width = receive_word();
            height = receive_word();
            if (!width || width > MAX_WIDTH || !height || height > MAX_PIXELS / width) {
                width = 0;
                send('!');
                continue;
            }
            first = 1;
            send('K');
        } else if (cmd == 'F' && width) {
            for (unsigned i = 0; i < width * height; ++i) pixels[i] = receive();
            if (first || scene_cut(width, height)) mode = DENOISE_RESET;
            else if (mode == DENOISE_RESET) mode = DENOISE_WARMUP;
            else mode = DENOISE_TRACK;
            first = 0;
            send('R');
            filter(width, height, mode);
        } else if (cmd == 'E' && width) {
            width = 0;
            send('K');
        } else {
            send('!');
        }
    }
}
