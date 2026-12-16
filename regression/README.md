# 第 68 组 CPU 回归测试

把 `regression.py`、`regression/` 和 `回归测试.command` 放到正在开发的工程根目录，和 `thinpad_top.xpr` 同级。macOS 可双击 `回归测试.command`。在工程根目录打开终端，运行下面这条命令也可以。

```sh
python3 regression.py
```

脚本对同一份 RTL 快照先跑 Lite，再跑 Full。两次各编译一个 Verilator 仿真器，每个用例都重新启动仿真。宏切换、编译和仿真都在系统临时目录完成。**脚本退出后，工程的宏保持原样。提交完整版前，仍需在 [thinpad_top.sv](../thinpad_top.srcs/sources_1/new/thinpad_top.sv) 顶部注释掉 `COD68_EXAM_LITE` 的定义。**

| 配置 | I-Cache | D-Cache | NPU、视频 | 全套通过标志 |
| --- | --- | --- | --- | --- |
| Lite | 32 行，128 B | 64 行，256 B | 关闭，MMIO 访问报错 | `26/26` |
| Full | 64 行，256 B | 256 行，1 KiB | 打开 | `28/28` |

两版各应显示 `指令 70/70，同步异常 13/13，中断 2/2`。指令数表示已执行的种类，最终结果看通过项数和最后一行的 `PASS`。失败返回非零退出码，单项失败后继续测试其余用例。若只筛选某几项，汇总只统计所选用例。

## 考试时怎么用

1. 拉取工程后先空跑一次，确认两版都过。
2. 只改新指令的 RTL，用 `--mode lite` 快速复查。需要追查某一项时用 `--only` 和 `--verbose`。
3. 用 [newinst.py](../新指令自测.md) 单独测题目指令的机器码、边界值和相邻指令依赖。常规回归负责现有 70 条指令。
4. 提交前运行完整回归，再在 Full 下重跑新指令，核对顶层宏，继续 Vivado 和课程平台评测。

```sh
python3 regression.py --mode lite
python3 regression.py --mode full
python3 regression.py --extensions
python3 regression.py --only ext_forward predict_mul predict_sacc
python3 regression.py --mode lite --only alu dependencies branches --verbose
python3 regression.py --only monitor
python3 regression.py --list
python3 regression.py --report result.json
```

测试旁边原始的无宏版本，用 `python3 regression.py --mode full --project ../cod26-grp68-dev`。若用 `--project` 指向未加入四个单元的旧版，脚本会明确提示并按旧版 51 条指令运行。若缺少部分模块会报告工程配置错误。

### 用新指令做专项测试

[example.S](example.S) 先用 ADD 演示 17 加 25 得 42。复制为 `my.S`，改 `.word`、输入和预期结果。紧跟一条依赖结果的 `sw` 检查前递。分支类指令可以让两条路径分别产生成功和失败值。

```sh
cp regression/example.S my.S
python3 regression.py --mode lite --program my.S --expect 42
python3 regression.py --program my.S --expect 42 --monitor
```

- 裸机入口为 `0x80000000`。将结果字写到 `0x80400000`，最后用 `j .`，仿真在 100000 周期后核对最终值。
- V1 入口为 `0x80100000`，保留返回地址 `ra`，结束用 `ret`，执行中避免输出串口数据。支持 4 字节对齐、最多 16 KiB 的下载程序。
- `--expect` 接受 32 位整数、负数或十六进制数。测试台检查 SRAM 引脚上四个字节均发生写入。自定义程序默认遇到异常就失败。
- 可直接给 `--program` 传按相应入口链接好的 `.bin`。传 `.S` 时用 GNU 汇编语法，通过 `.if MONITOR` 区分返回方式。

## 指令清单

依据 [sig_gen.sv](../thinpad_top.srcs/sources_1/new/cpu/sig_gen.sv)、[cpu_alu.sv](../thinpad_top.srcs/sources_1/new/cpu/cpu_alu.sv) 和 [cpu_top.sv](../thinpad_top.srcs/sources_1/new/cpu/cpu_top.sv)。两版 CPU 译码相同。

| 类别 | 数量 | 助记符 | 专项用例 |
| --- | ---: | --- | --- |
| 寄存器运算 | 10 | ADD SUB AND OR XOR SLT SLTU SLL SRL SRA | alu |
| 立即数运算 | 8 | ADDI ANDI ORI SLTI SLTIU SLLI SRLI SRAI | alu |
| 位操作扩展 | 3 | ANDN XNOR CLZ | alu |
| 高位立即数 | 2 | LUI AUIPC | alu |
| 读写内存 | 8 | LB LBU LH LHU LW SB SH SW | memory |
| 条件分支 | 6 | BEQ BNE BLT BGE BLTU BGEU | branches |
| 跳转 | 2 | JAL JALR | pressure |
| 屏障 | 3 | FENCE FENCE.I SFENCE.VMA | pressure、vm |
| CSR | 6 | CSRRW CSRRS CSRRC CSRRWI CSRRSI CSRRCI | privilege |
| 系统和返回 | 3 | ECALL EBREAK MRET | privilege |
| 组合运算 | 8 | ROTL ROTR MIN MAX MINU MAXU POPCNT BITREV | comb |
| RV32M | 8 | MUL MULH MULHSU MULHU DIV DIVU REM REMU | muldiv |
| 隐式累加器 | 1 | SACC | sacc |
| 非对齐访存 | 2 | ULD.W UST.W | unaligned、unaligned_fault |

当前未译码 XORI、压缩指令、原子和浮点指令。写汇编时特别注意 `not` 常展开为 XORI。伪指令按展开后的机器码统计。NPU 的 LDTILE 和 TMUL 通过 MMIO 提交，单独列在外设测试中。

[isa.py](isa.py) 保存编码与专项用例的映射。[测试台](tb_exam.sv) 在 CPU 推进时记录 MEM 级有效机器码，排除气泡、被冲掉的指令和意外陷阱。ECALL 和 EBREAK 由预期异常确认。只有对应专项真正执行过所要求的指令、汇编自检成功且测试台检查通过，该项才通过。数字表示指令种类和陷阱种类，未穷举全部输入组合。

## 功能与用例

两版共用以下 16 项，以及[四类新增单元的 9 项测试](extensions.md)。源文件见 [tests](tests/)，可用测试名筛选。

| 用例 | 检查内容 |
| --- | --- |
| lab5 | 小实验 5 求和，BaseRAM 的 `0x80000100` 写入 5050，串口收到 `done!` |
| alu | 23 条运算指令，78 个定向向量及 32 个 CLZ 单置位向量。覆盖回绕、符号、移位边界、源目标重叠和 x0 |
| branches | 六种条件分支都实际跳过和顺序执行过。检查有符号与无符号边界、方向切换、预测正确和错误恢复 |
| memory | BaseRAM 和 ExtRAM 的四个字节通道、两个半字、符号和零扩展、负偏移、最高地址及载入后立即取址 |
| dependencies | 32 个寄存器、同一 rd 连续写入、双源前递优先级、写回同拍读、载入与存储依赖 |
| regression | 原有裸机回归，三条位操作、字节与半字写入、两片 SRAM、x0 和错误路径冲刷 |
| pressure | JAL/JALR 链接地址、目标清最低位、错误路径不提交、load-use 暂停、交替访问和两种 FENCE.I 自修改场景 |
| cache | 两组间距分别制造代码与数据冲突，观察 I/D 命中和回填。用连续写把 8 项写缓冲填满，检查回绕、排空和读回 |
| csr_map | CSR 复位值、固定值、只读兼容项、写掩码和无效 mtvec 模式 |
| privcheck | 原有 mscratch 读写、主动触发非法指令、MRET、MPRV 和 4 MiB 映射 |
| privilege | 六种 CSR 读改写、只读保护、M/U 切换、异常现场、错误写回抑制和 MRET，检查 17 次陷阱顺序 |
| vm | Sv32 的 4 KiB 二级页与 4 MiB 大页，I/D TLB 命中、MXR、只读与不可执行页、无效 PTE、页表访问错误、重映射和刷新 |
| timer | CLINT 部分写、mtime 低位进位、定时中断屏蔽、直接和向量入口、U 模式陷入和返回重放 |
| uart_irq | 使用工程自带的串口中断例程，发送并比对 18 个字节，检查接收请求清除与 16 字节环形队列回绕 |
| priority | MTIP 和 MEIP 同时挂起，先处理外部中断再处理定时中断，检查被打断的指令只执行一次 |
| monitor | 启动原版 V1，串口执行 W、D、A、G、D。下载 59 个指令字，检查开始结束标志、串口读回和实际 SRAM 写入 |

| 专属用例 | 配置 | 检查内容 |
| --- | --- | --- |
| absent | Lite | NPU 和视频各读写一次，核对访问错误、mepc、mtval 和恢复。全程监视 DMA 与视频使能 |
| full_peripherals | Full | NPU 载入、完成位写 1 清除，视频 ID、背景色低八位读回 |
| video_patterns | Full | 测试卡、彩条、棋盘格、异或图样，核对 3200 个 RGB332 像素、7 行 DE 和行同步，检查无 DMA |
| peripherals | Full | 4×4 有符号 INT8 矩阵乘法与累加，跨 SRAM 步长、非法配置、DMA 读 8 字写 16 字、缓存可见性。视频翻页至 FB1，核对 DMA 前 400 字、前两行 1600 个像素和垂直同步脉宽 |

### 硬件范围

- CPU 为五级顺序流水线，预测器有 64 项、目标地址及两位饱和计数器。I/D Cache 直接映射，每行 4 B，写缓冲支持部分写合并和转发。测试台核对屏障执行时写缓冲已空，并检查对应刷新信号。
- 实现 M、U 两种权限级。主要 CSR 为 `mstatus misa mie mtvec mscratch mepc mcause mtval mip satp`。标识、环境配置等部分 CSR 固定读零，PMP 兼容地址不提供实际内存保护。I/D TLB 各 4 项，satp 的 ASID 读零，当前实现跳过 A/D 位更新。
- 13 类同步异常按内部编号分别为指令未对齐 0、取指访问 1、非法指令 2、断点 3、载入未对齐 4、载入访问 5、存储未对齐 6、存储访问 7、U/M 调用 8 和 11、取指页故障 12、读页故障 13、写页故障 15。日志里的 23、27 是内部五位中断编码，对应 `mcause=0x80000007` 和 `0x8000000b`。
- Wishbone 连接 BaseRAM、ExtRAM、UART、CLINT、NPU 和视频。两片 SRAM 各 4 MiB，基址分别为 `0x80000000`、`0x80400000`。UART 为 `0x10000000`，CLINT 为 `0x02000000`，NPU 为 `0x20000000`，视频为 `0x30000000`。Full 保留 CPU、NPU 和视频三路总线主设备。LED、数码管、Flash、USB、网口等在顶层接固定值或高阻。
- 仿真使用 PLL 和 SRAM 行为模型，按 115200 波特率驱动串口。结果只覆盖所列 RTL 场景。Vivado 时序、实板信号、课程平台隐藏用例、其他监控镜像及上层应用另需验证。

## 失败定位与环境

先看第一项 `FAIL`，用 `--only 用例名 --verbose` 复跑。意外陷阱会打印 PC、机器码、cause 和 tval。裸机测试失败时查看 `got` 的十六进制错误码，根据对应 `.S` 的编号找检查点。ALU 测试额外显示源文件行、x5 至 x7 和 a1。特权、虚存、定时器用例的低字节是阶段号，高位含义见各文件头。协议或像素错误会直接打印对应阶段、地址或坐标。

- 默认运行需要 Python 3.9+、Verilator 5、Make 和配套的 C++ 编译器。无需 Vivado、网络或额外 Python 包。
- [images](images/) 含预编译测试镜像及 SHA-256 清单。Lab 5 使用原 `sum.bin`，V1 使用课程 `kernel-5736926b5353.bin`。UART 优先用工程中的 `software/uart/uart_rx_irq.S`，精简上传包缺此文件时读取随附副本。
- 修改测试汇编后，脚本会检测源码变化并重新汇编该用例。此时及使用 `--assemble` 或自定义 `.S` 时，需要 RISC-V GNU binutils。可用 `python3 regression.py --refresh-images` 更新预编译副本，再跑全套确认。
- 编辑 CPU 后按原命令重跑即可。每次都从 `.xpr` 读取设计源顺序，使用当前 RTL 重新编译。若新增了 RTL 文件，记得将它加入工程的 `sources_1` 文件集。测试台只供仿真，无需添加到 Vivado 设计源。
