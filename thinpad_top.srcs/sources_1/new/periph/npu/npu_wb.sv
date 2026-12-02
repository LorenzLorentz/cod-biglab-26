// npu_wb.sv - NPU 的 Wishbone 从机封装
//
// 其功能如下：
// 1. 把 CPU 对 0x2000_0000 的 Wishbone 访问翻译成指令与 L0 读写：
//    写 CMD 寄存器将 LDTILE / TMUL 入队；写 A_BASE / B_BASE / C_BASE / m_m1
//    配置指令参数；写 L0A / L0B 数据端口填充暂存；读 L0C 取回结果。
// 2. 寄存器映射（基地址 0x2000_0000，掩码 0xFFFF_0000）：
//    0x00 CMD       W  [0] LDTILE；[1] TMUL；[2] acc
//    0x04 STATUS    R  [0] busy（队列非空或 core 正在执行）；[1] done（W1C）
//    0x08 A_BASE    W  TMUL 的 A 基址
//    0x0C B_BASE    W  LDTILE 的 B 基址
//    0x10 C_BASE    W  TMUL 的 C 基址
//    0x14 M_M1      W  TMUL 的 A/C 行数 M-1（0..M_MAX-1 -> M=1..M_MAX）
//    0x18 CMD_GROUP W  [6:0] A_BASE, [14:8] B_BASE, [24:16] C_BASE, [28:25] 列块数-1, [30] 等待前序指令, [31] acc
// 3. L0 地址空间(各段独立固定基址, 每段 2 bank, 地址高位选 bank):
//    0x1000..0x11FF L0A: 128 字(2 bank x 64)
//    0x1200..0x13FF L0B: 128 字(2 bank x 64; 4 字一个 4x4 子块)
//    0x1400..0x33FF L0C: 512 字(2 bank x 256; 每字 128bit = 4 x int32)
// 4. DMA 寄存器 (偏移 0x20..0x40) 由 npu_wb 译码后转发给 npu_dma:
//    0x20 SRC / 0x24 DST / 0x28 CNT / 0x2C SSTR / 0x30 DSTR /
//    0x34 SD2 / 0x38 CFG / 0x3C CMD ([0] 启动, [1] 等待前序指令) / 0x40 STATUS

module npu_wb #(
    parameter ADDR_WIDTH = 32,
    parameter DATA_WIDTH = 32,
    parameter PE_N       = 4,    // 脉动阵列大小（与 npu_core 一致）
    parameter L0A_DEPTH = 128,
    parameter L0B_DEPTH = 128,
    parameter L0C_DEPTH = 512,
    localparam L0A_DW = PE_N * 8,     // L0A 字宽（A 一行 PE_N 个 int8）
    localparam L0B_DW = PE_N * 8,     // L0B 字宽（B 一行 PE_N 个 int8）
    localparam L0C_DW = PE_N * 32,    // L0C 字宽（C 一行 PE_N 个 int32）
    localparam L0A_AW = $clog2(L0A_DEPTH),
    localparam L0B_AW = $clog2(L0B_DEPTH),
    localparam L0C_AW = $clog2(L0C_DEPTH),
    localparam M_MAX = ((L0A_DEPTH < L0C_DEPTH) ? L0A_DEPTH : L0C_DEPTH) / 2,
    localparam MM1_W  = $clog2(M_MAX)    // 行数 M-1 位宽
) (
    input  wire [ADDR_WIDTH-1:0] wb_adr_i,
    input  wire [DATA_WIDTH-1:0] wb_dat_i,
    output wire [DATA_WIDTH-1:0] wb_dat_o,
    input  wire                  wb_we_i,
    input  wire [DATA_WIDTH/8-1:0] wb_sel_i,
    input  wire                  wb_stb_i,
    output wire                  wb_ack_o,
    input  wire                  wb_cyc_i,
    output wire                  wb_err_o,
    output wire                  wb_rty_o,

    input  wire                  clk_i,
    input  wire                  rst_i,

    // 到 npu_core 的接口
    output wire                  ldtile_valid,
    output wire [L0B_AW-1:0]     ldtile_base,
    output wire                  tmul_valid,
    output wire [L0A_AW-1:0]     tmul_a_base,
    output wire [MM1_W-1:0]      tmul_m_m1,
    output wire [L0C_AW-1:0]     tmul_c_base,
    output wire                  tmul_acc,
    input  wire                  ldtile_ready,
    input  wire                  tmul_ready,
    input  wire                  core_busy,
    input  wire                  core_done,
    input  wire                  core_cr_ready,      // L0C 读端口 ready（高=可读；acc 读改写时低）

    output wire                  aw_valid,
    output wire [L0A_AW-1:0]     aw_addr,
    output wire [L0A_DW-1:0]     aw_data,
    output wire                  bw_valid,
    output wire [L0B_AW-1:0]     bw_addr,
    output wire [L0B_DW-1:0]     bw_data,
    output wire                  cr_valid,
    output wire [L0C_AW-1:0]     cr_addr,        // L0C 字地址（外部换算，lane 选择在 wb 侧）
    input  wire [L0C_DW-1:0]     cr_data,        // L0C 完整一行（PE_N 个 int32）

    // DMA 配置寄存器接口
    output logic dma_cfg_we,
    output logic [5:0] dma_cfg_addr,
    output logic [31:0] dma_cfg_wdata,
    output logic dma_cfg_rd,
    input  logic [31:0] dma_cfg_rdata
);

  // L0 地址空间：各段独立固定基址，范围由容量参数展开
  localparam [15:0] L0A_BASE = 16'h1000;
  localparam [15:0] L0B_BASE = 16'h1200;
  localparam [15:0] L0C_BASE = 16'h1400;
  localparam [15:0] L0A_END  = L0A_BASE + L0A_DEPTH * PE_N;
  localparam [15:0] L0B_END  = L0B_BASE + L0B_DEPTH * PE_N;
  localparam [15:0] L0C_END  = L0C_BASE + L0C_DEPTH * PE_N * 4;

  // ============ Wishbone 握手 ============
  localparam CMD_DEPTH = 8;
  localparam CMD_PTR_W = $clog2(CMD_DEPTH);
  logic [CMD_PTR_W:0] cmd_head, cmd_tail;
  wire cmd_empty = (cmd_head == cmd_tail);
  wire cmd_full = (cmd_head[CMD_PTR_W-1:0] == cmd_tail[CMD_PTR_W-1:0]) &&
                  (cmd_head[CMD_PTR_W] != cmd_tail[CMD_PTR_W]);

  typedef struct packed {
    logic group;
    logic [3:0] last;
    logic [2:0] op;
    logic [L0A_AW-1:0] a_base;
    logic [L0B_AW-1:0] b_base;
    logic [L0C_AW-1:0] c_base;
    logic [MM1_W-1:0] m_m1;
  } cmd_t;
  cmd_t cmd_fifo[CMD_DEPTH];
  wire cmd_t cmd = cmd_fifo[cmd_head[CMD_PTR_W-1:0]];

  logic group_mul;
  logic [3:0] group_idx;
  logic [L0C_AW-1:0] group_c_off;
  wire cmd_group = (wb_adr_i[15:0] == 16'h0018) && (&wb_sel_i);
  wire issue_ld = cmd.group ? !group_mul : cmd.op[0];
  wire issue_tm = cmd.group ? group_mul : cmd.op[1];
  wire cmd_issue = !rst_i && !cmd_empty && (!issue_ld || ldtile_ready) && (!issue_tm || tmul_ready);
  wire cmd_pop = cmd_issue && (!cmd.group || (group_mul && (group_idx == cmd.last)));
  wire cmd_write = wb_we_i && (cmd_group ||
                   ((wb_adr_i[15:0] == 16'h0000) && wb_sel_i[0] && (|wb_dat_i[1:0])));

  wire core_active = core_busy || !cmd_empty;
  wire dma_cmd = (wb_adr_i[15:0] == 16'h003c);
  wire wait_core = wb_we_i && ((cmd_group && wb_dat_i[30]) ||
                   (dma_cmd && wb_sel_i[0] && (&wb_dat_i[1:0])));

  reg req_pending;
  wire req = !rst_i && wb_cyc_i && wb_stb_i && !req_pending &&
             !(wait_core && core_active) && (!cmd_write || !cmd_full || cmd_pop);
  always_ff @(posedge clk_i) begin
    if (rst_i || !wb_cyc_i || !wb_stb_i || wb_ack_o) req_pending <= 1'b0;
    else if (req) req_pending <= 1'b1;
  end

  // 指令参数寄存器
  reg [L0A_AW-1:0] a_base;
  reg [L0B_AW-1:0] b_base;
  reg [L0C_AW-1:0] c_base;
  reg [MM1_W-1:0]  m_m1;
  always_ff @(posedge clk_i) begin
    if (rst_i) begin
      a_base <= '0; b_base <= '0; c_base <= '0; m_m1 <= '0;
    end else if (req && wb_we_i) begin
      case (wb_adr_i[15:0])
        16'h0008: if (wb_sel_i[0]) a_base <= wb_dat_i[L0A_AW-1:0];
        16'h000C: if (wb_sel_i[0]) b_base <= wb_dat_i[L0B_AW-1:0];
        16'h0010: if (wb_sel_i[0]) c_base <= wb_dat_i[L0C_AW-1:0];
        16'h0014: if (wb_sel_i[0]) m_m1 <= wb_dat_i[MM1_W-1:0];
        default: ;
      endcase
    end
  end

  // done 状态寄存器：core 完成时置位，软件 W1C 清除
  reg status_done;
  always_ff @(posedge clk_i) begin
    if (rst_i) begin
      status_done <= 1'b0;
    end else begin
      if (core_done) status_done <= 1'b1;
      if (req && wb_we_i) begin
        case (wb_adr_i[15:0])
          16'h0004: if (wb_dat_i[1]) status_done <= 1'b0;   // STATUS W1C
          default: ;
        endcase
      end
    end
  end

  // CMD 写入时保存参数, 队头按指令类型等待对应的 ready
  always_ff @(posedge clk_i) begin
    if (rst_i) begin
      cmd_head <= '0;
      cmd_tail <= '0;
    end else begin
      if (cmd_pop) cmd_head <= cmd_head + 1'b1;
      if (req && cmd_write) begin
        if (cmd_group) begin
          cmd_fifo[cmd_tail[CMD_PTR_W-1:0]] <= {
              1'b1, wb_dat_i[28:25], wb_dat_i[31], 2'b11,
              L0A_AW'(wb_dat_i[6:0]), L0B_AW'(wb_dat_i[14:8]), L0C_AW'(wb_dat_i[24:16]), m_m1
          };
        end else begin
          cmd_fifo[cmd_tail[CMD_PTR_W-1:0]] <= {1'b0, 4'b0, wb_dat_i[2:0], a_base, b_base, c_base, m_m1};
        end
        cmd_tail <= cmd_tail + 1'b1;
      end
    end
  end

  // 每个列块先 LDTILE 再 TMUL, 最后一条 TMUL 发出后队头出队.
  always_ff @(posedge clk_i) begin
    if (rst_i || cmd_pop) begin
      group_mul <= 1'b0;
      group_idx <= '0;
      group_c_off <= '0;
    end else if (cmd_issue) begin
      group_mul <= !group_mul;
      if (group_mul) begin
        group_idx <= group_idx + 1'b1;
        group_c_off <= group_c_off + L0C_AW'(cmd.m_m1) + 1'b1;
      end
    end
  end

  assign ldtile_valid = cmd_issue && issue_ld;
  assign tmul_valid   = cmd_issue && issue_tm;
  assign tmul_acc     = cmd.op[2];
  assign ldtile_base  = cmd.b_base + L0B_AW'(group_idx * PE_N);
  assign tmul_a_base  = cmd.a_base;
  assign tmul_m_m1    = cmd.m_m1;
  assign tmul_c_base  = cmd.c_base + group_c_off;

  // L0 地址译码
  wire [15:0] l0a_off = wb_adr_i[15:0] - L0A_BASE;
  wire [15:0] l0b_off = wb_adr_i[15:0] - L0B_BASE;
  wire [15:0] l0c_off = wb_adr_i[15:0] - L0C_BASE;
  wire in_l0a = (wb_adr_i[15:0] >= L0A_BASE) & (wb_adr_i[15:0] < L0A_END);
  wire in_l0b = (wb_adr_i[15:0] >= L0B_BASE) & (wb_adr_i[15:0] < L0B_END);
  wire in_l0c = (wb_adr_i[15:0] >= L0C_BASE) & (wb_adr_i[15:0] < L0C_END);

    // DMA 寄存器译码
    wire dma_sel = (wb_adr_i[15:0] >= 16'h0020) & (wb_adr_i[15:0] <= 16'h0040);
    assign dma_cfg_we = req & wb_we_i & dma_sel & (!dma_cmd || wb_sel_i[0]);
    assign dma_cfg_addr = wb_adr_i[5:0] - 6'h20;
    assign dma_cfg_wdata = wb_dat_i;
    assign dma_cfg_rd = req & ~wb_we_i & dma_sel;

  // L0A/L0B 写入
  // 注：此处的实现假设了 PE_N 等于 4；
  // 当 PE_N 大于 4 时，一次只能写入 A/B 一行的一部分，这里的逻辑需要修改
  assign aw_valid = req & wb_we_i & in_l0a;
  assign aw_addr  = l0a_off[L0A_AW+1:2];
  assign aw_data  = wb_dat_i;
  assign bw_valid = req & wb_we_i & in_l0b;
  assign bw_addr  = l0b_off[L0B_AW+1:2];
  assign bw_data  = wb_dat_i;

  // ============ L0C 读仲裁 ============
  // CPU 读 L0C 时，若 core 正在 acc 读改写（占用读端口），请求挂起；
  // core 空闲拍才发读，wishbone 的 ACK 同步延迟（CPU 忙等）。
  // L0C 每字 = PE_N*4 字节：字地址 = 字节偏移 >> (2+clog2(PE_N))，lane = 偏移的低位
  wire [L0C_AW-1:0] l0c_word_off = l0c_off[$clog2(PE_N)+L0C_AW+1 : $clog2(PE_N)+2];
  wire [$clog2(PE_N)-1:0] l0c_lane = l0c_off[$clog2(PE_N)+1 : 2];

  reg l0c_rd_pend;
  reg [L0C_AW-1:0] l0c_rd_addr;               // 挂起时的字地址
  reg [$clog2(PE_N)-1:0] l0c_rd_lane;         // 挂起/发读时的 lane（读数据取 32 位用）

  // ready-valid 协议：cr_valid 独立（请求即置位并保持，直到握手），不依赖 cr_ready；
  // 握手 = cr_valid & cr_ready（core 空闲）才真正发读。未握手期间 core 的
  // acc 读改写照常使用读端口（core 内仲裁，见 npu_core）。
  wire l0c_rd_req = req & ~wb_we_i & in_l0c;
  assign cr_valid = l0c_rd_pend || l0c_rd_req;   // valid 独立（请求即有效，挂起时保持）
  wire l0c_rd_hs  = cr_valid && core_cr_ready;   // ready-valid 握手（同时为 1 才生效）
  always_ff @(posedge clk_i) begin
    if (rst_i) begin
      l0c_rd_pend <= 1'b0;
      l0c_rd_addr <= '0;
      l0c_rd_lane <= '0;
    end else if (l0c_rd_req) begin
      l0c_rd_addr <= l0c_word_off;            // 锁存字地址（挂起或握手都用它）
      l0c_rd_lane <= l0c_lane;                // 锁存 lane（读数据取 32 位）
      if (!core_cr_ready) l0c_rd_pend <= 1'b1;   // 未握手：挂起（valid 保持）
    end else if (l0c_rd_hs) begin
      l0c_rd_pend <= 1'b0;                    // 握手完成
    end
  end

  assign cr_addr  = l0c_rd_pend ? l0c_rd_addr : l0c_word_off;

  // ============ ACK ============
  // 读执行拍：STATUS 读 = req；L0C 读 = l0c_rd_hs（可能因仲裁挂起而延迟）
    wire is_status_rd = req & ~wb_we_i & (wb_adr_i[15:0] == 16'h0004);
    wire is_dma_rd    = req & ~wb_we_i & dma_sel;
    wire rd_exec = wb_we_i ? 1'b0 : ((is_status_rd | is_dma_rd) ? req : l0c_rd_hs);   // L0C 读 = 握手拍

  reg rd_exec_reg;
  always_ff @(posedge clk_i) begin
    if (rst_i) rd_exec_reg <= 1'b0;
    else       rd_exec_reg <= rd_exec;
  end

  reg ack_reg;
  always_ff @(posedge clk_i) begin
    if (rst_i) ack_reg <= 1'b0;
    else if (wb_we_i) ack_reg <= req;                    // 队列满时等到有空位才应答
    else ack_reg <= rd_exec_reg;                         // 读事务（L0C 读含仲裁延迟）
  end
  assign wb_ack_o = ack_reg;
  assign wb_err_o = 1'b0;
  assign wb_rty_o = 1'b0;

  // ============ 读数据 ============
  // L0C 读结果取 32 位 lane
  wire [L0C_DW-1:0] cr_lane_shift = cr_data >> ({l0c_rd_lane,5'b0});

  reg [DATA_WIDTH-1:0] dat_reg;
  always_ff @(posedge clk_i) begin
        if (rd_exec_reg) begin
            if (wb_adr_i[15:0] == 16'h0004)
                dat_reg <= {30'b0, status_done, core_active};
            else if (dma_sel)
                dat_reg <= dma_cfg_rdata; // DMA STATUS (busy/done/err)
            else
                dat_reg <= cr_lane_shift[31:0];   // L0C 读结果（发读后 1 拍有效）
        end
  end
  assign wb_dat_o = dat_reg;

endmodule
