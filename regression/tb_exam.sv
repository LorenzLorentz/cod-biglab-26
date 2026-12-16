`timescale 1ns/1ps
// 仅用于本地 RTL 仿真。PLL 频率对应本组的 pll_example.xci。
module pll_example(input wire clk_in1, reset, output wire clk_out1, locked,
                   output logic clk_out2 = 0);
  assign locked = ~reset;
  assign clk_out1 = clk_in1;
  always #25 clk_out2 = ~clk_out2;
endmodule

// 按 SRAM 管脚和字节使能读写，写脉冲中点取样。此模型不检查芯片时序。
module exam_sram(input wire clk, ce_n, oe_n, we_n, input wire [3:0] be_n,
                 input wire [19:0] addr, inout wire [31:0] data);
  logic [31:0] mem [0:1048575];
  for (genvar lane = 0; lane < 4; lane++) begin
    assign data[lane*8+:8] = !ce_n && !oe_n && we_n && !be_n[lane]
                              ? mem[addr][lane*8+:8] : 8'hzz;
    always @(negedge clk)
      if (!ce_n && !we_n && !be_n[lane]) mem[addr][lane*8+:8] <= data[lane*8+:8];
  end
endmodule

module tb_exam;
  logic clk = 0, rst = 1, rxd = 1;
  wire txd;
  wire [31:0] bd, ed;
  wire [19:0] ba, ea;
  wire [3:0] bbe, ebe;
  wire bce, boe, bwe, ece, eoe, ewe;
  always #10 clk = ~clk;
  thinpad_top dut (
    .clk_50M(clk), .clk_11M0592(1'b0), .push_btn(1'b0), .reset_btn(rst),
    .touch_btn(4'b0), .dip_sw(32'b0), .txd(txd), .rxd(rxd),
    .uart_dataready(1'b0), .uart_tbre(1'b0), .uart_tsre(1'b0),
    .sl811_intrq(1'b0), .sl811_drq_n(1'b1), .dm9k_int(1'b0),
    .base_ram_data(bd), .base_ram_addr(ba), .base_ram_be_n(bbe),
    .base_ram_ce_n(bce), .base_ram_oe_n(boe), .base_ram_we_n(bwe),
    .ext_ram_data(ed), .ext_ram_addr(ea), .ext_ram_be_n(ebe),
    .ext_ram_ce_n(ece), .ext_ram_oe_n(eoe), .ext_ram_we_n(ewe)
  );
  exam_sram base(clk, bce, boe, bwe, bbe, ba, bd);
  exam_sram ext(clk, ece, eoe, ewe, ebe, ea, ed);

  // 50 MHz / 115200 = 434.03 个周期。独立采样 8N1，不读取 UART 内部状态。
  localparam int BIT_CLKS = 434;
  byte unsigned received[$];
  initial begin
    byte unsigned ch;
    wait (!rst);
    forever begin
      @(negedge txd);
      repeat (BIT_CLKS / 2) @(posedge clk);
      if (txd) $fatal(1, "UART start bit");
      for (int i = 0; i < 8; i++) begin
        repeat (BIT_CLKS) @(posedge clk);
        ch[i] = txd;
      end
      repeat (BIT_CLKS) @(posedge clk);
      if (!txd) $fatal(1, "UART stop bit");
      received.push_back(ch);
    end
  end

  task automatic send_byte(input byte unsigned ch);
    @(negedge clk);
    rxd = 0;
    repeat (BIT_CLKS) @(negedge clk);
    for (int i = 0; i < 8; i++) begin
      rxd = ch[i];
      repeat (BIT_CLKS) @(negedge clk);
    end
    rxd = 1;
    repeat (BIT_CLKS) @(negedge clk);
  endtask

  task automatic send_word(input logic [31:0] value);
    for (int i = 0; i < 4; i++) send_byte(value[i*8+:8]);
  endtask

  string phase;
  task automatic check_byte(input byte unsigned expected);
    byte unsigned got;
    while (received.size() == 0) @(negedge clk);
    got = received.pop_front();
    if (got != expected) $fatal(1, "%s UART got %02x, expected %02x", phase, got, expected);
  endtask

  task automatic check_string(input string msg);
    for (int i = 0; i < msg.len(); i++) check_byte(msg[i]);
  endtask

  task automatic check_dump(input logic [31:0] addr, value);
    logic [31:0] got;
    send_byte("D");
    send_word(addr);
    send_word(4);
    for (int i = 0; i < 4; i++) begin
      while (received.size() == 0) @(negedge clk);
      got[i*8+:8] = received.pop_front();
    end
    if (got !== value)
      $fatal(1, "%s UART [0x%08x] got 0x%08x, expected 0x%08x", phase, addr, got, value);
  endtask


  // 工作目录仅属于本次仿真。流水线推进时记录 MEM 级指令，排除气泡、
  // 被冲刷和发生故障的指令。ECALL 与 EBREAK 的正确效果就是对应异常。
  logic [31:0] addr, expected, allowed;
  bit watch;
  bit [3:0] written_lanes;
  wire written = &written_lanes;
  int fd, traps;
  bit user_trace;
  logic [31:0] user_end;
  bit pred_ok, pred_wrong, load_stall, ihit, ifill, dhit, dfill, itlb, dtlb;
  bit [7:0] taken_mask, fallthrough_mask;
  int sb_peak;
  wire [31:0] result = addr[22] ? ext.mem[addr[21:2]] : base.mem[addr[21:2]];
  wire [31:0] op = dut.u_cpu.ex_mem.inst;
  wire [4:0] cause = dut.u_cpu.mem_exc_cause;
  wire [31:0] pc_mem = dut.u_cpu.ex_mem.pc;
  always @(negedge clk) begin
    if (watch && addr[22] && !ece && !ewe && ea == addr[21:2])
      written_lanes <= written_lanes | ~ebe;
    if (watch && !addr[22] && !bce && !bwe && ba == addr[21:2])
      written_lanes <= written_lanes | ~bbe;
  end

  always @(posedge clk) if (!rst && !dut.sys_rst) begin
    if (dut.u_icache.fill) ifill <= 1;
    if (dut.u_dcache.fill_valid) dfill <= 1;
    if (int'(dut.u_dcache.sb_count) > sb_peak) sb_peak <= int'(dut.u_dcache.sb_count);
    // 只在一次新查询开始时记命中，排除当前页表遍历刚完成的回填。
    if (dut.u_wb_master.u_inst_channel.probe_translated && dut.inst_probe_valid &&
        dut.u_icache.lookup_idle && dut.cpu_inst_req)
      itlb <= 1;
    if (dut.u_wb_master.u_mem_channel.probe_translated && dut.mem_probe_valid &&
        dut.u_dcache.accept_lookup && dut.cpu_mem_req)
      dtlb <= 1;
    if (dut.cpu_step) begin
      if (dut.u_cpu.trap_taken) begin
        traps <= traps + 1;
        $display("TRAP cause=%0d pc=0x%08x inst=0x%08x tval=0x%08x",
                 cause, pc_mem, op, dut.u_cpu.mem_exc_tval);
        if (!allowed[cause] || traps >= 64) $fatal(1, "%s unexpected trap", phase);
      end
      if (fd != 0 && !written && (pc_mem != 0 || dut.u_cpu.ex_mem.pc_plus_4 != 0) &&
          (!user_trace || (pc_mem >= 32'h80100000 && pc_mem < user_end)) &&
          (!dut.u_cpu.trap_taken || cause == 8 || cause == 11 || cause == 3))
        $fdisplay(fd, "%08x", op);
      if (!dut.u_cpu.trap_taken) begin
        if ((op & 32'h707f) == 32'h000f && (!dut.u_cpu.ex_mem.is_fence || !dut.u_cpu.sb_empty))
          $fatal(1, "FENCE did not drain stores at %08x", pc_mem);
        if ((op & 32'h707f) == 32'h100f &&
            !(dut.u_cpu.fence_i_flush && dut.u_cpu.sb_empty && dut.u_cpu.icache_idle))
          $fatal(1, "FENCE.I missing flush or pending traffic at %08x", pc_mem);
        if ((op & 32'hfe007fff) == 32'h12000073 &&
            !(dut.u_cpu.sfence_vma_flush && dut.u_cpu.sb_empty))
          $fatal(1, "SFENCE.VMA missing flush or pending stores at %08x", pc_mem);
      end
      if (dut.u_cpu.load_use_hazard && !dut.u_cpu.mem_redirect_taken) load_stall <= 1;
      if (dut.u_icache.hit && dut.cpu_inst_req) ihit <= 1;
      if (dut.u_dcache.hit_load && dut.cpu_mem_req) dhit <= 1;
      if (dut.u_cpu.bpu_update_valid && dut.u_cpu.id_ex.br_type != 0) begin
        if (dut.u_cpu.redirect_taken)
          taken_mask[dut.u_cpu.id_ex.inst[14:12]] <= 1;
        else
          fallthrough_mask[dut.u_cpu.id_ex.inst[14:12]] <= 1;
        if (dut.u_cpu.id_ex.pred_taken && !dut.u_cpu.redirect_mispredict) pred_ok <= 1;
        if (dut.u_cpu.id_ex.pred_taken && dut.u_cpu.redirect_mispredict) pred_wrong <= 1;
      end
    end
`ifndef TEST_FULL
    if (dut.video_de || dut.video_clk || dut.video_dma_cyc_o || dut.npu_dma_cyc_o ||
        dut.video_dma_stb_o || dut.npu_dma_stb_o)
      $fatal(1, "Lite video/DMA active");
`endif
  end

`ifdef TEST_FULL
  `include "video_check.svh"
`endif
`ifdef TEST_EXTENSIONS
  `include "extension_check.svh"
`endif

  initial begin
    int limit;
    if (!$value$plusargs("CYCLES=%d", limit)) $fatal(1, "missing CYCLES");
    wait (!rst);
    repeat (limit) @(posedge clk);
    $fatal(1, "%s timeout %0d cycles, pc=0x%08x inst=0x%08x [0x%08x]=0x%08x",
           phase, limit, pc_mem, op, addr, result);
  end

  localparam logic [31:0] ENTRY = 32'h80100000;
  logic [31:0] code [0:4095];
  initial begin
    int words;
    string mode;
    byte unsigned ch;
    if (!$value$plusargs("MODE=%s", mode) || !$value$plusargs("ADDR=%h", addr) ||
        !$value$plusargs("TRAPS=%h", allowed) || !$value$plusargs("EXPECT=%h", expected))
      $fatal(1, "missing arguments");
`ifdef TEST_FULL
    if (dut.u_icache.ENTRIES != 64 || dut.u_dcache.ENTRIES != 256) $fatal(1, "Full cache sizes");
`else
    if (dut.u_icache.ENTRIES != 32 || dut.u_dcache.ENTRIES != 64) $fatal(1, "Lite cache sizes");
`endif
    if (dut.u_dcache.SB_DEPTH != 8) $fatal(1, "store buffer size");
    if ($test$plusargs("TRACE")) begin
      fd = $fopen("trace.txt", "w");
      if (!fd) $fatal(1, "cannot open trace");
    end
    phase = mode;
    $readmemh("base.hex", base.mem);
    repeat (10) @(negedge clk);
    rst = 0;
    if (mode == "monitor") begin
      if (!$value$plusargs("WORDS=%d", words)) $fatal(1, "missing WORDS");
      user_trace = $test$plusargs("USER_TRACE");
      user_end = ENTRY + words * 4;
      $readmemh("user.hex", code);
      phase = "V1 boot";
      check_string("MONITOR for RISC-V - initialized.");
      $display("V1 boot OK");
      phase = "W";
      send_byte("W");
      check_byte(4);
      phase = "D kernel";
      check_dump(32'h80000000, 32'h00000d17);
      phase = "A";
      send_byte("A");
      send_word(ENTRY);
      send_word(words * 4);
      for (int i = 0; i < words; i++) send_word(code[i]);
      phase = "G";
      watch = 1;
      send_byte("G");
      send_word(ENTRY);
      check_byte(6);
      check_byte(7);
      phase = "D result";
      check_dump(addr, expected);
      $display("V1 W/D/A/G/D OK, %0d program words", words);
    end else if (mode == "uart_irq") begin
      // 使用工程自带的 16 字节环形队列，连续收发 18 字节，覆盖下标回绕。
      repeat (500) @(posedge clk);
      for (int n = 0; n < 18; n++) begin
        ch = n == 0 ? 8'h00 : n == 1 ? 8'hff : 8'(n * 37);
        send_byte(ch);
        check_byte(ch);
      end
      repeat (2*BIT_CLKS) @(posedge clk);
      if (received.size() != 0 || dut.uart_rx_irq) $fatal(1, "extra bytes or pending RX interrupt");
    end else if (mode == "custom") begin
      watch = 1;
      // 自定义程序可能先清零输出区，固定预算结束后再检查最终值。
      repeat (100000) @(posedge clk);
    end else begin
      watch = 1;
      if (mode == "lab5") check_string("done!");
      if (mode == "priority") send_byte(8'ha5);
      wait (written);
      repeat (16) @(posedge clk);
    end
    if (mode != "uart_irq" && (!written || result !== expected)) begin
      if (mode == "alu")
        $display("ALU case 0x%0x expected(a1)=0x%08x x5=0x%08x x6=0x%08x x7=0x%08x",
                 result, dut.u_cpu.u_reg_file.rf[11], dut.u_cpu.u_reg_file.rf[5],
                 dut.u_cpu.u_reg_file.rf[6], dut.u_cpu.u_reg_file.rf[7]);
      $fatal(1, "%s [0x%08x] got 0x%08x, expected 0x%08x, lanes=%04b", mode, addr, result, expected, written_lanes);
    end
    if (mode == "pressure" && !load_stall) $fatal(1, "no load-use stall");
    if (mode == "branches" && (taken_mask != 8'hf3 || fallthrough_mask != 8'hf3 || !pred_ok || !pred_wrong))
      $fatal(1, "branch taken=%02x not-taken=%02x predicted-taken correct=%b wrong=%b",
             taken_mask, fallthrough_mask, pred_ok, pred_wrong);
    if (mode == "cache") begin
      $display("CACHE I=%b/%b D=%b/%b SB_peak=%0d", ihit, ifill, dhit, dfill, sb_peak);
      if (!(ihit && ifill && dhit && dfill) || sb_peak != 8) $fatal(1, "cache/store buffer coverage");
    end
    if (mode == "vm" && !(itlb && dtlb)) $fatal(1, "TLB probe hit I=%b D=%b", itlb, dtlb);
`ifdef TEST_EXTENSIONS
    check_extensions(mode);
`endif
`ifdef TEST_FULL
    if ($test$plusargs("VIDEO_CHECK") || $test$plusargs("PATTERN_CHECK")) check_video();
`endif
    if (fd) $fclose(fd);
    $display("PASS %s traps=%0d", mode, traps);
    $finish;
  end
endmodule
