/* 裸机 RISC-V 工具链没有 newlib 头文件, 这里提供最小 stdint.h */
#ifndef BENCH_STDINT_H
#define BENCH_STDINT_H
typedef signed char int8_t;
typedef unsigned char uint8_t;
typedef short int16_t;
typedef unsigned short uint16_t;
typedef int int32_t;
typedef unsigned int uint32_t;
typedef long long int64_t;
typedef unsigned long long uint64_t;
typedef unsigned int uintptr_t;
#endif
