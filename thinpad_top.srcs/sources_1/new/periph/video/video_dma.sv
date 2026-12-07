module video_dma (
    input logic clk,
    input logic rst,
    input logic enable,

    input logic fetch_start,
    input logic [31:0] fetch_base,
    input logic [8:0] fetch_words,
    input logic fetch_bank,
    output logic fetch_done,
    output logic fetch_done_bank,

    output logic lb_we,
    output logic [7:0] lb_waddr,
    output logic [31:0] lb_wdata,
    output logic lb_wbank,

    output logic wb_cyc_o,
    output logic wb_stb_o,
    output logic wb_we_o,
    output logic [2:0] wb_cti_o,
    output logic [31:0] wb_adr_o,
    output logic [31:0] wb_dat_o,
    output logic [3:0] wb_sel_o,
    input logic wb_ack_i,
    input logic [31:0] wb_dat_i
);
    typedef enum logic [2:0] {
        S_IDLE,
        S_FETCH,
        S_BURST,
        S_GAP,
        S_DONE
    } state_t;

    state_t state;
    logic [31:0] addr_q;
    logic [8:0] left_q;
    logic [7:0] idx_q;
    logic [3:0] burst_q;
    logic bank_q;

    assign lb_we = (state == S_BURST) && wb_ack_i;
    assign lb_waddr = idx_q;
    assign lb_wdata = wb_dat_i;
    assign lb_wbank = bank_q;

    always_comb begin
        wb_cyc_o = 1'b0;
        wb_stb_o = 1'b0;
        wb_we_o = 1'b0;
        wb_cti_o = 3'b000;
        wb_adr_o = 32'b0;
        wb_dat_o = 32'b0;
        wb_sel_o = 4'hF;

        if (state == S_BURST) begin
            wb_cyc_o = 1'b1;
            wb_stb_o = 1'b1;
            wb_adr_o = addr_q;
            wb_cti_o = (burst_q > 4'd1 && left_q > 9'd1) ? 3'b010 : 3'b111;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= S_IDLE;
            addr_q <= 32'b0;
            left_q <= 9'b0;
            idx_q <= 8'b0;
            burst_q <= 4'b0;
            bank_q <= 1'b0;
            fetch_done <= 1'b0;
            fetch_done_bank <= 1'b0;
        end else begin
            fetch_done <= 1'b0;

            case (state)
                S_IDLE: begin
                    if (enable && fetch_start) begin
                        addr_q <= fetch_base;
                        left_q <= fetch_words;
                        idx_q <= 8'b0;
                        burst_q <= 4'b0;
                        bank_q <= fetch_bank;
                        state <= S_FETCH;
                    end
                end

                S_FETCH: begin
                    if (!enable || left_q == 9'd0) state <= S_DONE;
                    else if (burst_q == 4'd0) begin
                        burst_q <= 4'd8;
                        state <= S_BURST;
                    end
                end

                S_BURST: begin
                    if (!enable) begin
                        state <= S_DONE;
                    end else if (wb_ack_i) begin
                        addr_q <= addr_q + 32'd4;
                        left_q <= left_q - 9'd1;
                        idx_q <= idx_q + 8'd1;
                        burst_q <= burst_q - 4'd1;
                        if (burst_q == 4'd1 || left_q == 9'd1) state <= S_GAP;
                    end
                end

                S_GAP: begin
                    burst_q <= 4'b0;
                    state <= S_FETCH;
                end

                S_DONE: begin
                    fetch_done <= 1'b1;
                    fetch_done_bank <= bank_q;
                    state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
