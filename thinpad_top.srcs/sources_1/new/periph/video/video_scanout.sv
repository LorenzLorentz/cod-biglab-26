module video_scanout (
    input logic clk,
    input logic rst,

    input logic enable,
    input logic test_mode,
    input logic [1:0] pattern_sel,
    input logic [31:0] fb0_base,
    input logic [31:0] fb1_base,
    input logic [7:0] bg_color,
    input logic flip_req,
    input logic flip_now,

    input logic lb_we_i,
    input logic [7:0] lb_waddr_i,
    input logic [31:0] lb_wdata_i,
    input logic lb_wbank_i,

    output logic fetch_start_o,
    output logic [31:0] fetch_base_o,
    output logic [8:0] fetch_words_o,
    output logic fetch_bank_o,
    input logic fetch_done_i,
    input logic fetch_done_bank_i,

    output logic active_buf_o,
    output logic frame_start_o,
    output logic [31:0] frame_count_o,
    output logic [9:0] line_y_o,
    output logic in_vblank_o,
    output logic frame_ready_o,
    output logic flip_pending_o,
    output logic underrun_pulse_o,

    output logic [2:0] red,
    output logic [2:0] green,
    output logic [1:0] blue,
    output logic hsync,
    output logic vsync,
    output logic de
);
    logic [11:0] hdata;
    logic [11:0] vdata;
    logic hsync_i;
    logic vsync_i;
    logic de_i;

    vga #(12, 800, 856, 976, 1040, 600, 637, 643, 666, 1, 1) u_vga (
        .clk(clk),
        .hsync(hsync_i),
        .vsync(vsync_i),
        .hdata(hdata),
        .vdata(vdata),
        .data_enable(de_i)
    );

    logic [2:0] pat_red;
    logic [2:0] pat_green;
    logic [1:0] pat_blue;

    video_pattern u_pattern (
        .x(hdata),
        .y(vdata),
        .frame(frame_count_o[7:0]),
        .mode(pattern_sel),
        .red(pat_red),
        .green(pat_green),
        .blue(pat_blue)
    );

    (* ram_style = "distributed" *) logic [31:0] linebuf[0:511];

    always_ff @(posedge clk) begin
        if (lb_we_i) linebuf[{lb_wbank_i, lb_waddr_i}] <= lb_wdata_i;
    end

    logic frame_start_w;
    logic line_end_w;
    assign frame_start_w = (hdata == 12'd0) && (vdata == 12'd600);
    assign line_end_w = (hdata == 12'd1039);

    logic active_buf_q;
    logic flip_pending_q;
    logic cur_bank;
    logic fetch_bank_q;
    logic [1:0] line_ready;
    logic cur_ready;
    logic [31:0] next_line_base;
    logic [31:0] frame_count_q;
    logic fetch_start_q;
    logic underrun_pulse_q;
    logic frame_synced_q;

    logic cur_ready_next;
    assign cur_ready_next = line_ready[fetch_bank_q] ||
        (fetch_done_i && fetch_done_bank_i == fetch_bank_q);

    logic [31:0] read_word;
    logic [7:0] fb_pixel;
    logic [7:0] pat_pixel;
    logic use_fb;

    assign read_word = linebuf[{cur_bank, hdata[9:2]}];
    assign fb_pixel = read_word[8*hdata[1:0]+:8];
    assign pat_pixel = {pat_red, pat_green, pat_blue};
    assign use_fb = enable && !test_mode && cur_ready;

    always_ff @(posedge clk) begin
        if (rst) begin
            active_buf_q <= 1'b0;
            flip_pending_q <= 1'b0;
            cur_bank <= 1'b0;
            fetch_bank_q <= 1'b1;
            line_ready <= 2'b00;
            cur_ready <= 1'b0;
            next_line_base <= 32'b0;
            frame_count_q <= 32'b0;
            fetch_start_q <= 1'b0;
            underrun_pulse_q <= 1'b0;
            frame_synced_q <= 1'b0;
        end else begin
            fetch_start_q <= 1'b0;
            underrun_pulse_q <= 1'b0;

            if (flip_req || flip_now) begin
                flip_pending_q <= 1'b1;
            end

            if (fetch_done_i) begin
                line_ready[fetch_done_bank_i] <= 1'b1;
            end

            if (frame_start_w) begin
                frame_synced_q <= 1'b1;
                frame_count_q <= frame_count_q + 32'd1;
                active_buf_q <= flip_pending_q ? ~active_buf_q : active_buf_q;
                flip_pending_q <= 1'b0;
                next_line_base <= (flip_pending_q ^ active_buf_q) ? fb1_base : fb0_base;
                fetch_bank_q <= ~cur_bank;
                line_ready[~cur_bank] <= 1'b0;
                fetch_start_q <= 1'b1;
            end else if (line_end_w && frame_synced_q) begin
                if (vdata < 12'd599) begin
                    cur_bank <= fetch_bank_q;
                    cur_ready <= cur_ready_next;

                    if (enable && !test_mode && !cur_ready_next) underrun_pulse_q <= 1'b1;

                    if (vdata < 12'd598) begin
                        next_line_base <= next_line_base + 32'd800;
                        fetch_bank_q <= ~fetch_bank_q;
                        line_ready[~fetch_bank_q] <= 1'b0;
                        fetch_start_q <= 1'b1;
                    end
                end else if (vdata == 12'd665) begin
                    cur_bank <= fetch_bank_q;
                    cur_ready <= cur_ready_next;

                    if (enable && !test_mode && !cur_ready_next) underrun_pulse_q <= 1'b1;

                    next_line_base <= next_line_base + 32'd800;
                    fetch_bank_q <= ~fetch_bank_q;
                    line_ready[~fetch_bank_q] <= 1'b0;
                    fetch_start_q <= 1'b1;
                end
            end
        end
    end

    assign fetch_start_o = fetch_start_q;
    assign fetch_base_o = next_line_base;
    assign fetch_words_o = 9'd200;
    assign fetch_bank_o = fetch_bank_q;
    assign active_buf_o = active_buf_q;
    assign frame_start_o = frame_start_w;
    assign frame_count_o = frame_count_q;
    assign line_y_o = vdata[9:0];
    assign in_vblank_o = vdata >= 12'd600;
    assign frame_ready_o = cur_ready;
    assign flip_pending_o = flip_pending_q;
    assign underrun_pulse_o = underrun_pulse_q;

    assign hsync = hsync_i;
    assign vsync = vsync_i;
    assign de = de_i;
    assign {red, green, blue} = use_fb ? fb_pixel : ((enable && !test_mode) ? bg_color : pat_pixel);
endmodule
