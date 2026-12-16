"""对照 sig_gen.sv 的既有指令。按机器码统计，避免把汇编伪指令或错误路径算作覆盖。"""

# (掩码, 固定位) -> 指令名。掩码只约束 sig_gen 真正检查的字段。
ENCODINGS = {}


def group(mask, base, names):
    for f3, name in enumerate(names.split()):
        if name != "-":
            ENCODINGS[mask, base | (f3 << 12)] = name


group(0xfe00707f, 0x00000033, "ADD SLL SLT SLTU XOR SRL OR AND")
group(0xfe00707f, 0x40000033, "SUB - - - XNOR SRA - ANDN")
group(0x707f, 0x13, "ADDI - SLTI SLTIU - - ORI ANDI")
group(0xfe00707f, 0x13, "- SLLI - - - SRLI")
group(0xfe00707f, 0x40000013, "- - - - - SRAI")
group(0xfff0707f, 0x60001013, "CLZ")
group(0x7f, 0x37, "LUI")
group(0x7f, 0x17, "AUIPC")
group(0x7f, 0x6f, "JAL")
group(0x707f, 0x67, "JALR")
group(0x707f, 0x63, "BEQ BNE - - BLT BGE BLTU BGEU")
group(0x707f, 0x03, "LB LH LW - LBU LHU")
group(0x707f, 0x23, "SB SH SW")
group(0x707f, 0x0f, "FENCE FENCE.I")
group(0x707f, 0x73, "- CSRRW CSRRS CSRRC - CSRRWI CSRRSI CSRRCI")
group(0xffffffff, 0x00000073, "ECALL")
group(0xffffffff, 0x00100073, "EBREAK")
group(0xffffffff, 0x30200073, "MRET")
group(0xfe007fff, 0x12000073, "SFENCE.VMA")

BASE_ISA = set(ENCODINGS.values())
group(0x707f, 0x0b, "ROTL ROTR MIN MAX MINU MAXU POPCNT BITREV")
group(0xfe00707f, 0x02000033, "MUL MULH MULHSU MULHU DIV DIVU REM REMU")
group(0x707f, 0x5b, "SACC")
group(0x707f, 0x7b, "ULD.W - UST.W")
ISA = set(ENCODINGS.values())
EXT_ISA = ISA - BASE_ISA
CAUSES = {0, 1, 2, 3, 4, 5, 6, 7, 8, 11, 12, 13, 15}
# 5 位内部编码最高位表示中断，对应 mcause[31]。
IRQS = {16 + 7, 16 + 11}

# 指令要由对应专项用例真正执行。仅在其他测试的初始化代码里出现不够。
REQUIRED = {
    "alu": "ADD SUB AND OR XOR SLT SLTU SLL SRL SRA ANDN XNOR ADDI ANDI ORI SLTI SLTIU SLLI SRLI SRAI CLZ LUI AUIPC",
    "branches": "BEQ BNE BLT BGE BLTU BGEU",
    "memory": "LB LBU LH LHU LW SB SH SW",
    "pressure": "JAL JALR FENCE FENCE.I",
    "privilege": "CSRRW CSRRS CSRRC CSRRWI CSRRSI CSRRCI ECALL EBREAK MRET",
    "vm": "SFENCE.VMA",
    "comb": "ROTL ROTR MIN MAX MINU MAXU POPCNT BITREV",
    "muldiv": "MUL MULH MULHSU MULHU DIV DIVU REM REMU",
    "sacc": "SACC",
    "unaligned": "ULD.W UST.W",
    "unaligned_fault": "ULD.W UST.W",
    "ext_forward": "ULD.W UST.W SACC ROTL ROTR MUL DIV",
    "predict_mul": "MUL FENCE.I",
    "predict_sacc": "SACC FENCE.I",
}
if len(BASE_ISA) != 51 or len(EXT_ISA) != 19 or ISA != set(" ".join(REQUIRED.values()).split()):
    raise ValueError("检查指令清单和用例对应关系")
REQUIRED["ext_v1"] = " ".join(sorted(EXT_ISA))


def executed(trace):
    words = {int(line, 16) for line in trace.read_bytes().splitlines()}
    return {name for (mask, value), name in ENCODINGS.items()
            if any(word & mask == value for word in words)}
