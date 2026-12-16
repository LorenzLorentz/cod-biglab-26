// 由 tb_exam 引入。+VIDEO_CHECK 配合 Full 的 peripherals.S。
// 只依赖两种顶层配置都有的 DMA 接线和 RGB332 引脚。
bit video_check_enabled;
initial video_check_enabled = $test$plusargs("VIDEO_CHECK");
int npu_reads = 0, npu_writes = 0;
logic [31:0] mat_b_addr;
int video_words = 0, video_pixels = 0, line_cycles = -1;

function automatic logic [7:0] pixel_at(input int offset);
    return offset[7:0] + 8'ha5;
endfunction

always @(posedge clk) begin : peripheral_bus_checks
    logic [31:0] addr_expected;
    logic [7:0] rgb;
    if (video_check_enabled && !dut.sys_rst) begin
        if (dut.npu_dma_ack_i) begin
            if (!dut.npu_dma_cyc_o || !dut.npu_dma_stb_o || dut.npu_dma_sel_o != 4'hf)
                $fatal(1, "NPU DMA invalid handshake");
            if (dut.npu_dma_we_o) begin
                if (npu_reads != 8 || dut.npu_dma_adr_o !== 32'h8041_0000 + npu_writes * 4)
                    $fatal(1, "NPU DMA write %0d at %08x", npu_writes, dut.npu_dma_adr_o);
                npu_writes <= npu_writes + 1;
            end else begin
                // A 的四字来自 ExtRAM，B 的四字来自跳过一个填充字的 BaseRAM。
                if (npu_reads < 4) addr_expected = 32'h8042_0000 + npu_reads * 4;
                else if (npu_reads == 4) begin
                    if (dut.npu_dma_adr_o[31:22] != 10'h200 || |dut.npu_dma_adr_o[1:0])
                        $fatal(1, "NPU DMA B start at %08x", dut.npu_dma_adr_o);
                    mat_b_addr <= dut.npu_dma_adr_o;
                    addr_expected = dut.npu_dma_adr_o;
                end else addr_expected = mat_b_addr + (npu_reads - 4) * 4 + (npu_reads >= 6 ? 4 : 0);
                if (dut.npu_dma_adr_o !== addr_expected)
                    $fatal(1, "NPU DMA read %0d at %08x, expected %08x",
                           npu_reads, dut.npu_dma_adr_o, addr_expected);
                npu_reads <= npu_reads + 1;
            end
        end

        if (dut.video_dma_ack_i && video_words < 400) begin
            addr_expected = 32'h8060_2000 + video_words * 4;
            if (!dut.video_dma_cyc_o || !dut.video_dma_stb_o || dut.video_dma_we_o ||
                dut.video_dma_sel_o != 4'hf || dut.video_dma_adr_o !== addr_expected)
                $fatal(1, "video DMA read %0d at %08x, expected %08x",
                       video_words, dut.video_dma_adr_o, addr_expected);
            for (int lane = 0; lane < 4; lane++) begin
                if (dut.video_dma_rdata_i[lane*8+:8] !== pixel_at(video_words*4 + lane))
                    $fatal(1, "video DMA data at %08x = %08x, bad byte lane %0d",
                           addr_expected, dut.video_dma_rdata_i, lane);
            end
            video_words <= video_words + 1;
        end

        // 首次 DMA 在消隐期发出。此后从首个 DE 开始检查两个 1040 周期行。
        if (video_words > 0 && line_cycles < 2080 && (line_cycles >= 0 || dut.video_de)) begin
            int pos;
            pos = line_cycles < 0 ? 0 : line_cycles;
            if (dut.video_de !== ((pos % 1040) < 800))
                $fatal(1, "video DE mismatch at line cycle %0d", pos);
            if (dut.video_de) begin
                rgb = {dut.video_red, dut.video_green, dut.video_blue};
                if (rgb !== pixel_at(video_pixels))
                    $fatal(1, "RGB332 pixel %0d got %02x, expected %02x",
                           video_pixels, rgb, pixel_at(video_pixels));
                video_pixels <= video_pixels + 1;
            end
            line_cycles <= pos + 1;
        end
    end
end

// 图样测试固定在首帧第 1、3、5、7 行。由外部 DE 的消隐到有效边沿定位，
// 跳过写 CTRL 的过渡行。参考颜色不依赖 DUT 内的模式位和像素计数器。
bit pattern_check_enabled;
initial pattern_check_enabled = $test$plusargs("PATTERN_CHECK");
bit pattern_blanking_seen = 0;
int pattern_cycles = -1, pattern_pixels = 0;
int vsync_high_cycles = 0, vsync_pulses = 0;
bit vsync_prev = 0;

function automatic logic [7:0] pattern_rgb(input int x, y);
    logic [8:0] bits;
    bits = 9'(x ^ y);
    if (y == 7) return {bits[7:5], bits[6:4], bits[8:7]};
    if (y == 5) return (x / 32) % 2 == 1 ? 8'hff : 8'h00;
    if (y == 1 && (x == 0 || x == 799)) return 8'he0;
    case (x / 100)
        0: return 8'hff;
        1: return 8'hfc;
        2: return 8'h1f;
        3: return 8'h1c;
        4: return 8'he3;
        5: return 8'he0;
        6: return 8'h03;
        default: return 8'h00;
    endcase
endfunction

always @(posedge clk) begin : pattern_and_sync_checks
    int pos, x, y;
    logic [7:0] rgb;
    if (pattern_check_enabled && !dut.sys_rst) begin
        if (dut.video_dma_cyc_o || dut.video_dma_stb_o || dut.npu_dma_cyc_o || dut.npu_dma_stb_o)
            $fatal(1, "unexpected DMA in pattern mode");
        if (!dut.video_de) pattern_blanking_seen <= 1;
        if ((pattern_cycles >= 0 || (pattern_blanking_seen && dut.video_de)) &&
            pattern_cycles < 7 * 1040) begin
            pos = pattern_cycles < 0 ? 0 : pattern_cycles;
            x = pos % 1040;
            y = 1 + pos / 1040;
            if (dut.video_de !== (x < 800) || dut.video_hsync !== (x >= 856 && x < 976) ||
                dut.video_vsync !== 1'b0)
                $fatal(1, "VGA timing mismatch x=%0d y=%0d, DE=%b HS=%b VS=%b",
                       x, y, dut.video_de, dut.video_hsync, dut.video_vsync);
            if (y[0] && x < 800) begin
                rgb = {dut.video_red, dut.video_green, dut.video_blue};
                if (rgb !== pattern_rgb(x, y))
                    $fatal(1, "pattern pixel x=%0d y=%0d got %02x, expected %02x",
                           x, y, rgb, pattern_rgb(x, y));
                pattern_pixels <= pattern_pixels + 1;
            end
            pattern_cycles <= pos + 1;
        end
    end

    // 运行至下一帧的 peripherals.S 能观测到第 637..642 行的垂直同步。
    if (video_check_enabled && !dut.sys_rst) begin
        vsync_prev <= dut.video_vsync;
        if (dut.video_vsync) begin
            if (dut.video_de) $fatal(1, "VGA DE asserted during VSYNC");
            if (!vsync_prev) vsync_pulses <= vsync_pulses + 1;
            vsync_high_cycles <= vsync_high_cycles + 1;
        end
    end
end

task automatic check_video();
    if (pattern_check_enabled) begin
        if (pattern_cycles != 7 * 1040 || pattern_pixels != 3200)
            $fatal(1, "incomplete pattern check: cycles=%0d pixels=%0d", pattern_cycles, pattern_pixels);
        $display("4 patterns: 3200 RGB332 pixels, 7 DE/HSYNC lines, no DMA");
    end
    if (video_check_enabled) begin
        if (vsync_pulses != 1 || vsync_high_cycles != 6 * 1040 || vsync_prev)
            $fatal(1, "VGA VSYNC pulses=%0d high cycles=%0d", vsync_pulses, vsync_high_cycles);
        $display("VGA VSYNC width 6240 cycles OK");
        if (npu_reads != 8 || npu_writes != 16 || video_words != 400 ||
            video_pixels != 1600 || line_cycles != 2080)
            $fatal(1, "incomplete NPU DMA R/W=%0d/%0d, video words=%0d, pixels=%0d, cycles=%0d",
                   npu_reads, npu_writes, video_words, video_pixels, line_cycles);
        $display("NPU DMA R/W=8/16, video DMA first 400 words and 1600 RGB332 pixels OK");
    end
endtask
