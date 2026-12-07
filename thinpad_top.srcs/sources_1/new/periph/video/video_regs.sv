module video_regs (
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

    // 配置
    output logic enable_o,
    output logic test_mode_o,
    output logic [1:0] pattern_sel_o,
    output logic [31:0] fb0_base_o,
    output logic [31:0] fb1_base_o,
    output logic [7:0] bg_color_o,

    // 翻转请求
    output logic flip_req_o,
    output logic flip_now_o,

    // scanout 状态
    input logic in_vblank_i,
    input logic active_buf_i,
    input logic flip_pending_i,
    input logic frame_ready_i,
    input logic fifo_empty_i,
    input logic [31:0] frame_count_i,
    input logic [9:0] line_y_i,
    input logic underrun_pulse_i
);
    logic enable_q;
    logic test_mode_q;
    logic [1:0] pattern_sel_q;
    logic [31:0] fb0_base_q;
    logic [31:0] fb1_base_q;
    logic [7:0] bg_color_q;
    logic [31:0] underrun_count_q;

    logic wb_ack_q;
    logic wb_req;
    logic [31:0] status_word;
    assign wb_req = wb_cyc_i && wb_stb_i && !wb_ack_q;
    assign wb_ack_o = wb_ack_q;
    assign status_word = {
        25'b0,
        (underrun_count_q != 32'b0),
        fifo_empty_i,
        frame_ready_i,
        active_buf_i,
        flip_pending_i,
        in_vblank_i,
        enable_q
    };

    always_comb begin
        wb_dat_o = 32'b0;
        if (wb_req && !wb_we_i) begin
            unique case (wb_adr_i[7:0])
                8'h00: wb_dat_o = 32'h5649_4431; // ID
                8'h04: wb_dat_o = status_word; // STATUS
                8'h0C: wb_dat_o = {28'b0, pattern_sel_q, test_mode_q, enable_q}; // CTRL
                8'h10: wb_dat_o = fb0_base_q; // FB0_BASE
                8'h14: wb_dat_o = fb1_base_q; // FB1_BASE
                8'h18: wb_dat_o = {31'b0, active_buf_i}; // ACTIVE
                8'h1C: wb_dat_o = frame_count_i; // FRAME_COUNT
                8'h20: wb_dat_o = {22'b0, line_y_i}; // LINE_Y
                8'h24: wb_dat_o = {24'b0, bg_color_q}; // BG_COLOR
                8'h28: wb_dat_o = underrun_count_q; // UNDERRUN
                default: wb_dat_o = 32'b0;
            endcase
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            enable_q <= 1'b0;
            test_mode_q <= 1'b1;
            pattern_sel_q <= 2'b00;
            fb0_base_q <= 32'h8070_0000;
            fb1_base_q <= 32'h8078_0000;
            bg_color_q <= 8'h00;
            underrun_count_q <= 32'b0;
            flip_req_o <= 1'b0;
            flip_now_o <= 1'b0;
            wb_ack_q <= 1'b0;
        end else begin
            flip_req_o <= 1'b0;
            flip_now_o <= 1'b0;
            wb_ack_q <= wb_req;

            if (underrun_pulse_i && underrun_count_q != 32'hFFFF_FFFF)
                underrun_count_q <= underrun_count_q + 32'd1;

            if (wb_req && wb_we_i) begin
                unique case (wb_adr_i[7:0])
                    8'h08: begin // COMMIT
                        if (wb_dat_i[0]) flip_req_o <= 1'b1;
                        if (wb_dat_i[1]) flip_now_o <= 1'b1;
                    end
                    8'h0C: begin // CTRL
                        enable_q <= wb_dat_i[0];
                        test_mode_q <= wb_dat_i[1];
                        pattern_sel_q <= wb_dat_i[3:2];
                    end
                    8'h10: fb0_base_q <= wb_dat_i; // FB0_BASE
                    8'h14: fb1_base_q <= wb_dat_i; // FB1_BASE
                    8'h24: bg_color_q <= wb_dat_i[7:0]; // BG_COLOR
                    8'h28: if (wb_dat_i[0]) underrun_count_q <= 32'b0; // UNDERRUN
                    default: ;
                endcase
            end
        end
    end

    assign enable_o = enable_q;
    assign test_mode_o = test_mode_q;
    assign pattern_sel_o = pattern_sel_q;
    assign fb0_base_o = fb0_base_q;
    assign fb1_base_o = fb1_base_q;
    assign bg_color_o = bg_color_q;
endmodule
