# exam 分支新增指令与回归

在含 `thinpad_top.xpr` 的工程根目录运行。第一条跑新增单元的测试，第二条只复现三处流水线问题，第三条连同旧功能和外设一起检查。

```sh
python3 regression.py --extensions
python3 regression.py --only ext_forward predict_mul predict_sacc --verbose
python3 regression.py --report result.json
```

## 四类新增功能

硬件来自 `4b7f4df`，随后合并到 `53b9464`。原回归只要求执行 51 种指令。对 `6a72bce` 的原有 17 项 Lite 和 19 项 Full 测试逐项观察，两个配置均没有提交过下面的 19 种指令。新的 [isa.py](isa.py) 要求各专项记录到对应指令，V1 用例另对下载到用户区的程序核对 19 种指令。

| 模块 | 编码 | 功能 |
| --- | --- | --- |
| [comb_unit](../thinpad_top.srcs/sources_1/new/cpu/comb_unit.sv) | opcode `0x0b`，funct3 从 0 到 7 | 依次为 ROTL、ROTR、MIN、MAX、MINU、MAXU、POPCNT、BITREV。旋转量取低 5 位。最后两条只读 rs1。funct7 不参与译码 |
| [multi_cycle_unit](../thinpad_top.srcs/sources_1/new/cpu/multi_cycle_unit.sv) | opcode `0x33`，funct7 为 `1` | RV32M 的 MUL、MULH、MULHSU、MULHU、DIV、DIVU、REM、REMU。乘法迭代 64 次，非零除数的除法迭代 32 次，等待时冻结流水线 |
| [state_unit](../thinpad_top.srcs/sources_1/new/cpu/state_unit.sv) | opcode `0x5b`，funct3 为 `0` | SACC 将 rs1 加到隐式累加器，低 32 位同时写回 rd 和累加器。复位清零。rd 为 x0 时仍更新累加器 |
| [unaligned_mem](../thinpad_top.srcs/sources_1/new/cpu/unaligned_mem.sv) | opcode `0x7b`，funct3 为 `0` 或 `2` | ULD.W 用 I 型偏移，UST.W 用 S 型偏移。按字对齐时访问一次，跨字时先低地址再高地址。原有 LW、SW 未对齐时仍应触发异常 |

[顶层 CPU](../thinpad_top.srcs/sources_1/new/cpu/cpu_top.sv) 增加状态相关停顿、乘除握手和拆分访存。跨字访问的第一拍只推进访存通路，整条指令要等最后一拍才提交。[工程文件](../thinpad_top.xpr) 已加入四个模块，Lite 和 Full 均启用。普通 XORI 依然需要单独实现。

## 新增的 9 项测试

| 用例 | 核对内容 |
| --- | --- |
| [comb](tests/comb.S) | 38 组定向运算、64 组单置位扫描、6 段依赖与冲刷。测试台还检查一元操作的未使用 rs2 不触发伪相关 |
| [muldiv](tests/muldiv.S) | 65 组定向运算、6 段流水线测试。含 3 种高位积、除零、最小负数除以 −1、负数余数和连续依赖。检查启动与取走结果次数 |
| [sacc](tests/sacc.S) | 状态复位、回绕、连续累加、x0、暂停和异常。检查实际状态写入 36 次、停顿时无提交，按顺序核对异常 2、2、5 |
| [unaligned](tests/unaligned.S) | 两片 SRAM 上偏移 0 到 3、立即数边界、相邻数据保护、载入依赖和跨 SRAM。监视两次握手 |
| [unaligned_fault](tests/unaligned_fault.S) | 两拍各自触发的读写访问错误与页故障、跨非连续物理页、重试。检查故障拍地址和第一拍已写字节，捕获 8 次预期异常 |
| [ext_forward](tests/ext_forward.S) | 检查跨字读写暂停时，后继指令的两个输入能否取到最近结果。另测 ULD.W、UST.W、乘除、组合指令和 SACC 交错 |
| [predict_mul](tests/predict_mul.S) | 同一地址的跳转改为 MUL，执行 FENCE.I 后重新取指，核对乘积 |
| [predict_sacc](tests/predict_sacc.S) | 将跳转改为 SACC，原目标另有一条 SACC，检查程序走向和累加次数 |
| [ext_v1](tests/ext_v1.S) | 串口 W/D/A/G/D 下载 89 个指令字，运行全部 19 种扩展。比较运算结果并核对 SRAM 和串口读回 |

## 如何读懂三项失败

在 `6a72bce` 上运行补齐的测试，Lite 为 23/26，Full 为 25/28。两版都能执行 70 种指令，仍有三组组合场景的结果错误。看最后的通过项数和退出码来判断整体结果。

1. **ext_forward，错误码 `0xbadf0002`。** 先把 t1 从 9 改成 42，在读取 t1 之前插入一次 `ULD.W`，使访存从偏移 9 开始。期待读到 42，旧结果为 9。偏移改成 8 就正常。跨字中间拍清空了 MEM/WB，暂停的 EX 失去了前递值。修复要保留这拍的 WB 数据，同时让 D-Cache 的中间拍继续推进。
2. **predict_mul，读回 `0x00000005`。** 先执行一次跳转，再用 `mul t2,t0,t1` 覆盖同一位置并执行 FENCE.I。输入 2 和 3，期望 6。预测器仍记得旧目标，EX 发现误预测时旧逻辑跳过了乘法，走了加法通路。要保留当前指令的启动和等待，只清除错误路径上的后续指令。
3. **predict_sacc，错误码 `0xbad17001`。** 先训练一次跳转，再用 SACC 覆盖该位置。原目标第一条恰好也是 SACC。它造成的状态依赖阻止了 PC 纠正。应让误预测重定向优先于即将被冲掉的指令引起的暂停。

上述结果来自 Verilator 顶层 RTL 仿真。V1 案例验证串口下载和执行。计时、资源占用及平台功能分数需要另做 Vivado 和实板验证。
