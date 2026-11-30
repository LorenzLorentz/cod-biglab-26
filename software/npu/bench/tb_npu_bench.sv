`timescale 1ns / 1ps

// NPU 性能 benchmark 的 SoC 级仿真:
// 把 build/npu_bench/bench.hex 装进 BaseRAM, 把 build/npu_bench/cfg.hex
// (magic + CFG_DATA)写到 0x8010_0000, 复位后运行 CPU + NPU.
// 串口输出到 "BENCH-DONE" 或超时后打印并结束.
module tb_npu_bench;

  localparam int PROG_WORDS = 16384; // 64 KB, 足够放 bench.bin
  localparam logic [31:0] CFG_ADDR = 32'h8010_0000;

  logic [31:0] prog [0:PROG_WORDS-1];
  logic [31:0] cfg [0:1];

  wire clk_50M, clk_11M0592;

  reg push_btn;
  reg reset_btn;
  reg [3:0] touch_btn;
  reg [31:0] dip_sw;

  wire [15:0] leds;
  wire [7:0] dpy0, dpy1;

  wire [31:0] base_ram_data, ext_ram_data;
  wire [19:0] base_ram_addr, ext_ram_addr;
  wire [3:0] base_ram_be_n, ext_ram_be_n;
  wire base_ram_ce_n, base_ram_oe_n, base_ram_we_n;
  wire ext_ram_ce_n, ext_ram_oe_n, ext_ram_we_n;

  wire txd, rxd;

  reg [7:0] uart_rx[$];
  always @(posedge uart.rxd_data_ready) uart_rx.push_back(uart.rxd_data);

  // 最近的 10 个字符, 用于检测 "BENCH-DONE"
  reg [79:0] tail = 80'h0;
  reg bench_done = 1'b0;
  always @(posedge uart.rxd_data_ready) begin
    tail <= {tail[71:0], uart.rxd_data};
    if ({tail[71:0], uart.rxd_data} == 80'h42454E43482D444F4E45)
      bench_done <= 1'b1;
  end

  function automatic logic [31:0] dut_mem_read(logic [31:0] addr);
    logic [19:0] w = addr[21:2];
    if (addr[22] == 1'b0)
      return {base2.mem_array1[w], base2.mem_array0[w], base1.mem_array1[w], base1.mem_array0[w]};
    return {ext2.mem_array1[w], ext2.mem_array0[w], ext1.mem_array1[w], ext1.mem_array0[w]};
  endfunction

  initial begin
    string s;
    int timeout_cycles = 200_000_000;
    int cycles = 0;

    if (!$value$plusargs("TIMEOUT=%d", timeout_cycles))
      timeout_cycles = 200_000_000;

    dip_sw = 32'h0;
    touch_btn = 0;
    reset_btn = 0;
    push_btn = 0;
    #10;

    for (int i = 0; i < PROG_WORDS; i++) prog[i] = 32'h0;
    $readmemh("build/npu_bench/bench.hex", prog);

    for (int i = 0; i < PROG_WORDS; i++) begin
      base1.mem_array0[i] = prog[i][7:0];
      base1.mem_array1[i] = prog[i][15:8];
      base2.mem_array0[i] = prog[i][23:16];
      base2.mem_array1[i] = prog[i][31:24];
    end

    // CFG 位于 0x8010_0000(BaseRAM 字偏移 0x40000)
    $readmemh("build/npu_bench/cfg.hex", cfg);
    begin
      logic [19:0] w = CFG_ADDR[21:2];
      base1.mem_array0[w] = cfg[0][7:0];
      base1.mem_array1[w] = cfg[0][15:8];
      base2.mem_array0[w] = cfg[0][23:16];
      base2.mem_array1[w] = cfg[0][31:24];
      base1.mem_array0[w+1] = cfg[1][7:0];
      base1.mem_array1[w+1] = cfg[1][15:8];
      base2.mem_array0[w+1] = cfg[1][23:16];
      base2.mem_array1[w+1] = cfg[1][31:24];
    end

    #90;
    reset_btn = 1;
    #100;
    reset_btn = 0;

    while (!bench_done && cycles < timeout_cycles) begin
      @(posedge clk_50M);
      cycles++;
    end

    // 等最后几个字符发完
    #5ms;

    s = "";
    foreach (uart_rx[i]) s = {s, $sformatf("%c", uart_rx[i])};
    $display("---- UART ----");
    $write("%s", s);
    $display("--------------");

    if (!bench_done) begin
      $display("tb_npu_bench: TIMEOUT after %0d cycles, %0d UART bytes", cycles, uart_rx.size());
      $fatal(1, "tb_npu_bench: timeout");
    end

    $display("tb_npu_bench: DONE after %0d cycles", cycles);
    $finish;
  end

  thinpad_top dut (
      .clk_50M(clk_50M),
      .clk_11M0592(clk_11M0592),
      .push_btn(push_btn),
      .reset_btn(reset_btn),
      .touch_btn(touch_btn),
      .dip_sw(dip_sw),
      .leds(leds),
      .dpy1(dpy1),
      .dpy0(dpy0),
      .txd(txd),
      .rxd(rxd),
      .uart_rdn(),
      .uart_wrn(),
      .uart_dataready(1'b0),
      .uart_tbre(1'b0),
      .uart_tsre(1'b0),
      .base_ram_data(base_ram_data),
      .base_ram_addr(base_ram_addr),
      .base_ram_ce_n(base_ram_ce_n),
      .base_ram_oe_n(base_ram_oe_n),
      .base_ram_we_n(base_ram_we_n),
      .base_ram_be_n(base_ram_be_n),
      .ext_ram_data(ext_ram_data),
      .ext_ram_addr(ext_ram_addr),
      .ext_ram_ce_n(ext_ram_ce_n),
      .ext_ram_oe_n(ext_ram_oe_n),
      .ext_ram_we_n(ext_ram_we_n),
      .ext_ram_be_n(ext_ram_be_n),
      .flash_d(),
      .flash_a(),
      .flash_rp_n(),
      .flash_vpen(),
      .flash_oe_n(),
      .flash_ce_n(),
      .flash_byte_n(),
      .flash_we_n(),
      .sl811_a0(),
      .sl811_wr_n(),
      .sl811_rd_n(),
      .sl811_cs_n(),
      .sl811_rst_n(),
      .sl811_dack_n(),
      .sl811_intrq(1'b0),
      .sl811_drq_n(1'b1),
      .dm9k_cmd(),
      .dm9k_sd(),
      .dm9k_iow_n(),
      .dm9k_ior_n(),
      .dm9k_cs_n(),
      .dm9k_pwrst_n(),
      .dm9k_int(1'b0),
      .video_red(),
      .video_green(),
      .video_blue(),
      .video_hsync(),
      .video_vsync(),
      .video_clk(),
      .video_de()
  );

  clock osc (
      .clk_11M0592(clk_11M0592),
      .clk_50M (clk_50M)
  );

  uart_model uart (
      .rxd(txd),
      .txd(rxd)
  );

  sram_model base1 (
      .DataIO(base_ram_data[15:0]),
      .Address(base_ram_addr[19:0]),
      .OE_n(base_ram_oe_n),
      .CE_n(base_ram_ce_n),
      .WE_n(base_ram_we_n),
      .LB_n(base_ram_be_n[0]),
      .UB_n(base_ram_be_n[1])
  );
  sram_model base2 (
      .DataIO(base_ram_data[31:16]),
      .Address(base_ram_addr[19:0]),
      .OE_n(base_ram_oe_n),
      .CE_n(base_ram_ce_n),
      .WE_n(base_ram_we_n),
      .LB_n(base_ram_be_n[2]),
      .UB_n(base_ram_be_n[3])
  );
  sram_model ext1 (
      .DataIO(ext_ram_data[15:0]),
      .Address(ext_ram_addr[19:0]),
      .OE_n(ext_ram_oe_n),
      .CE_n(ext_ram_ce_n),
      .WE_n(ext_ram_we_n),
      .LB_n(ext_ram_be_n[0]),
      .UB_n(ext_ram_be_n[1])
  );
  sram_model ext2 (
      .DataIO(ext_ram_data[31:16]),
      .Address(ext_ram_addr[19:0]),
      .OE_n(ext_ram_oe_n),
      .CE_n(ext_ram_ce_n),
      .WE_n(ext_ram_we_n),
      .LB_n(ext_ram_be_n[2]),
      .UB_n(ext_ram_be_n[3])
  );

endmodule
