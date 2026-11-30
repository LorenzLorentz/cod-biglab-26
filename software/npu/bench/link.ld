/* 裸机 benchmark 链接脚本: 程序加载到 BaseRAM*/
ENTRY(_start)
MEMORY {
  ram (rwx) : ORIGIN = 0x80000000, LENGTH = 4M
}
SECTIONS {
    .text : { *(.text.start) *(.text*) *(.rodata*) } > ram
    .data : { *(.data*) } > ram
    .bss : {
        __bss_start = .;
        *(.bss*) *(COMMON)
        __bss_end = .;
    } > ram
}
