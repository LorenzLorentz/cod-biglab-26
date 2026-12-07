module video_top (
    input logic clk,
    input logic rst,

    input logic wb_cyc_i,
    input logic wb_stb_i,
    input logic wb_we_i,
    input logic [31:0] wb_adr_i,
    input logic [31:0] wb_dat_i,
    input logic [3:0] wb_sel_i,
    output logic wb_ack_o,
    output logic [31:0] wb_dat_o,

    output logic vdma_cyc_o,
    output logic vdma_stb_o,
    output logic vdma_we_o,
    output logic [2:0] vdma_cti_o,
    output logic [31:0] vdma_adr_o,
    output logic [31:0] vdma_dat_o,
    output logic [3:0] vdma_sel_o,
    input logic vdma_ack_i,
    input logic [31:0] vdma_dat_i,

    output logic [2:0] video_red,
    output logic [2:0] video_green,
    output logic [1:0] video_blue,
    output logic video_hsync,
    output logic video_vsync,
    output logic video_de,
    output logic video_clk
);
    logic enable;
    logic test_mode;
    logic [1:0] pattern_sel;
    logic [31:0] fb0_base;
    logic [31:0] fb1_base;
    logic [7:0] bg_color;
    logic flip_req;
    logic flip_now;

    logic active_buf;
    logic frame_start;
    logic [31:0] frame_count;
    logic [9:0] line_y;
    logic in_vblank;
    logic frame_ready;
    logic flip_pending;
    logic underrun_pulse;

    logic fetch_start;
    logic [31:0] fetch_base;
    logic [8:0] fetch_words;
    logic fetch_bank;
    logic fetch_done;
    logic fetch_done_bank;

    logic lb_we;
    logic [7:0] lb_waddr;
    logic [31:0] lb_wdata;
    logic lb_wbank;

    video_regs u_regs (
        .clk(clk),
        .rst(rst),
        .wb_cyc_i(wb_cyc_i),
        .wb_stb_i(wb_stb_i),
        .wb_we_i(wb_we_i),
        .wb_adr_i(wb_adr_i),
        .wb_dat_i(wb_dat_i),
        .wb_sel_i(wb_sel_i),
        .wb_ack_o(wb_ack_o),
        .wb_dat_o(wb_dat_o),
        .enable_o(enable),
        .test_mode_o(test_mode),
        .pattern_sel_o(pattern_sel),
        .fb0_base_o(fb0_base),
        .fb1_base_o(fb1_base),
        .bg_color_o(bg_color),
        .flip_req_o(flip_req),
        .flip_now_o(flip_now),
        .in_vblank_i(in_vblank),
        .active_buf_i(active_buf),
        .flip_pending_i(flip_pending),
        .frame_ready_i(frame_ready),
        .fifo_empty_i(1'b0),
        .frame_count_i(frame_count),
        .line_y_i(line_y),
        .underrun_pulse_i(underrun_pulse)
    );

    video_scanout u_scanout (
        .clk(clk),
        .rst(rst),
        .enable(enable),
        .test_mode(test_mode),
        .pattern_sel(pattern_sel),
        .fb0_base(fb0_base),
        .fb1_base(fb1_base),
        .bg_color(bg_color),
        .flip_req(flip_req),
        .flip_now(flip_now),
        .lb_we_i(lb_we),
        .lb_waddr_i(lb_waddr),
        .lb_wdata_i(lb_wdata),
        .lb_wbank_i(lb_wbank),
        .fetch_start_o(fetch_start),
        .fetch_base_o(fetch_base),
        .fetch_words_o(fetch_words),
        .fetch_bank_o(fetch_bank),
        .fetch_done_i(fetch_done),
        .fetch_done_bank_i(fetch_done_bank),
        .active_buf_o(active_buf),
        .frame_start_o(frame_start),
        .frame_count_o(frame_count),
        .line_y_o(line_y),
        .in_vblank_o(in_vblank),
        .frame_ready_o(frame_ready),
        .flip_pending_o(flip_pending),
        .underrun_pulse_o(underrun_pulse),
        .red(video_red),
        .green(video_green),
        .blue(video_blue),
        .hsync(video_hsync),
        .vsync(video_vsync),
        .de(video_de)
    );

    video_dma u_dma (
        .clk(clk),
        .rst(rst),
        .enable(enable),
        .fetch_start(fetch_start),
        .fetch_base(fetch_base),
        .fetch_words(fetch_words),
        .fetch_bank(fetch_bank),
        .fetch_done(fetch_done),
        .fetch_done_bank(fetch_done_bank),
        .lb_we(lb_we),
        .lb_waddr(lb_waddr),
        .lb_wdata(lb_wdata),
        .lb_wbank(lb_wbank),
        .wb_cyc_o(vdma_cyc_o),
        .wb_stb_o(vdma_stb_o),
        .wb_we_o(vdma_we_o),
        .wb_cti_o(vdma_cti_o),
        .wb_adr_o(vdma_adr_o),
        .wb_dat_o(vdma_dat_o),
        .wb_sel_o(vdma_sel_o),
        .wb_ack_i(vdma_ack_i),
        .wb_dat_i(vdma_dat_i)
    );

    assign video_clk = clk;
endmodule
