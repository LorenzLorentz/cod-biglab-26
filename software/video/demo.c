#include "video.h"

#define UART_BASE 0x10000000ul
#define UART_DATA (UART_BASE + 0x00)
#define UART_STATUS (UART_BASE + 0x05)
#define UART_RX_READY (1u << 0)

// ExtRAM 预装一张图片和两段三帧视频, 按 1/2/3 选择.
static const video_source_t sources[] = {
    {(const uint8_t*)0x80400000u, 1, 1, 0},
    {(const uint8_t*)0x80480000u, 3, 12, 1},
    {(const uint8_t*)0x80600000u, 3, 12, 1},
};

int main(void) {
    if (!video_init() || !video_select(&sources[0])) {
        return 1;
    }
    for (;;) {
        if (*(volatile signed char*)(uintptr_t)UART_STATUS & UART_RX_READY) {
            int key = *(volatile signed char*)(uintptr_t)UART_DATA;
            if (key >= '1' && key <= '3') {
                video_select(&sources[key - '1']);
            }
        }
        video_poll();
    }
}
