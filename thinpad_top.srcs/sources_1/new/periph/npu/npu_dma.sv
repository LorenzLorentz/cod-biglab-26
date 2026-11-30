module npu_dma #(
    parameter int L0A_AW = 6,
    parameter int L0B_AW = 2,
    parameter int L0C_AW = 6
) (
    input logic clk,
    input logic rst,

    // 配置寄存器接口
    input logic cfg_we,
    input logic [5:0] cfg_addr,
    input logic [31:0] cfg_wdata,
    output logic [31:0] cfg_rdata,

    // Wishbone master
    output logic wb_cyc_o,
    output logic wb_stb_o,
    output logic wb_we_o,
    output logic [31:0] wb_adr_o,
    output logic [31:0] wb_dat_o,
    output logic [3:0] wb_sel_o,
    input logic wb_ack_i,
    input logic wb_err_i,
    input logic [31:0] wb_dat_i,

    // L0 写口 (mem -> L0)
    output logic l0a_we,
    output logic [L0A_AW-1:0] l0a_addr,
    output logic [31:0] l0a_wdata,
    output logic l0b_we,
    output logic [L0B_AW-1:0] l0b_addr,
    output logic [31:0] l0b_wdata,

    // L0C 读口 (L0 -> mem)
    output logic l0c_re,
    output logic [L0C_AW-1:0] l0c_addr,
    input logic [127:0] l0c_rdata,
    input logic l0c_ready,

    output logic busy,
    output logic done,
    output logic err
);
    // 寄存器偏移
    localparam [5:0] R_SRC  = 6'h00;
    localparam [5:0] R_DST  = 6'h04;
    localparam [5:0] R_CNT  = 6'h08;
    localparam [5:0] R_SSTR = 6'h0C;
    localparam [5:0] R_DSTR = 6'h10;
    localparam [5:0] R_SD2  = 6'h14;
    localparam [5:0] R_CFG  = 6'h18;
    localparam [5:0] R_CMD  = 6'h1C;
    localparam [5:0] R_STA  = 6'h20;

    // 配置寄存器
    logic [31:0] src_q, dst_q;
    logic [11:0] n0_m1, n1_m1;
    logic [7:0] n2_m1;
    logic [15:0] s0_q, s1_q, d0_q, d1_q, s2_q, d2_q;
    logic [3:0] cfg_q;
    logic done_q, err_q;

    // 状态机
    // 状态定义
    typedef enum logic [3:0] {
        D_IDLE,
        D_RD, // 发内存读
        D_L0_WR, // 写 L0A/L0B
        D_L0_RD, // 发 L0C 读 (ready-valid)
        D_L0_RD_WAIT, // 收 L0C 读数据
        D_WR, // 4 个 32bit 内存写
        D_ADV, // 推进三层循环
        D_END // 错误结束
    } dma_state_t;
    dma_state_t state;

    logic [31:0] src, dst;
    logic [31:0] rd_data;
    logic [127:0] cword;
    logic [15:0] s0, s1, d0, d1, s2, d2;
    logic [15:0] c0, c1, c2;
    logic [15:0] n0, n1, n2;
    logic [31:0] b1_s, b2_s, b1_d, b2_d;
    logic dir;
    logic [1:0] target;
    logic [1:0] lane;

    assign busy = (state != D_IDLE);
    assign cfg_rdata = {29'b0, err_q, done_q, busy};

    wire start = cfg_we && (cfg_addr == R_CMD) && cfg_wdata[0] && (state == D_IDLE);
    wire cfg_bad = cfg_q[0] ? ((cfg_q[2:1] != 2'd2) || !cfg_q[3])
        : ((cfg_q[2:1] == 2'd2) ||  cfg_q[3]);

    always_ff @(posedge clk) begin
        if (rst) begin
            src_q <= '0;
            dst_q <= '0;
            n0_m1 <= '0;
            n1_m1 <= '0;
            n2_m1 <= '0;
            s0_q <= '0;
            s1_q <= '0;
            d0_q <= '0;
            d1_q <= '0;
            s2_q <= '0;
            d2_q <= '0;
            cfg_q <= '0;
            done_q <= 1'b0;
            err_q <= 1'b0;
            state <= D_IDLE;
            src <= '0;
            dst <= '0;
            rd_data <= '0;
            cword <= '0;
            s0 <= '0; s1 <= '0; s2 <= '0;
            d0 <= '0; d1 <= '0; d2 <= '0;
            c0 <= '0; c1 <= '0; c2 <= '0;
            n0 <= '0; n1 <= '0; n2 <= '0;
            b1_s <= '0; b2_s <= '0; b1_d <= '0; b2_d <= '0;
            dir <= 1'b0;
            target <= 2'd0;
            lane <= 2'd0;
        end else begin
            // 配置寄存器写
            if (cfg_we) begin
                case (cfg_addr)
                    R_SRC: src_q <= cfg_wdata;
                    R_DST: dst_q <= cfg_wdata;
                    R_CNT: begin
                        n0_m1 <= cfg_wdata[11:0];
                        n1_m1 <= cfg_wdata[23:12];
                        n2_m1 <= cfg_wdata[31:24];
                    end
                    R_SSTR: begin
                        s0_q <= cfg_wdata[15:0];
                        s1_q <= cfg_wdata[31:16];
                    end
                    R_DSTR: begin
                        d0_q <= cfg_wdata[15:0];
                        d1_q <= cfg_wdata[31:16];
                    end
                    R_SD2: begin
                        s2_q <= cfg_wdata[15:0];
                        d2_q <= cfg_wdata[31:16];
                    end
                    R_CFG: cfg_q <= cfg_wdata[3:0];
                    R_STA: if (cfg_wdata[1]) done_q <= 1'b0;
                    default: ;
                endcase
            end

            case (state)
                D_IDLE: begin
                    if (start) begin
                        src <= src_q;
                        dst <= dst_q;
                        s0 <= s0_q; s1 <= s1_q; s2 <= s2_q;
                        d0 <= d0_q; d1 <= d1_q; d2 <= d2_q;
                        n0 <= {4'b0, n0_m1} + 16'd1;
                        n1 <= {4'b0, n1_m1} + 16'd1;
                        n2 <= {8'b0, n2_m1} + 16'd1;
                        c0 <= {4'b0, n0_m1} + 16'd1;
                        c1 <= {4'b0, n1_m1} + 16'd1;
                        c2 <= {8'b0, n2_m1} + 16'd1;
                        b1_s <= src_q;
                        b2_s <= src_q;
                        b1_d <= dst_q;
                        b2_d <= dst_q;
                        dir <= cfg_q[0];
                        target <= cfg_q[2:1];
                        done_q <= 1'b0;
                        err_q <= 1'b0;

                        if (cfg_bad) begin
                            err_q <= 1'b1;
                            done_q <= 1'b1;
                        end else begin
                            state <= cfg_q[0] ? D_L0_RD : D_RD;
                        end
                    end
                end

                D_RD: begin
                    if (wb_ack_i) begin
                        rd_data <= wb_dat_i;
                        if (wb_err_i) begin
                            err_q <= 1'b1;
                            state <= D_END;
                        end else begin
                            state <= D_L0_WR;
                        end
                    end
                end

                D_L0_WR: state <= D_ADV;

                D_L0_RD: begin
                    if (l0c_ready) state <= D_L0_RD_WAIT;
                end

                D_L0_RD_WAIT: begin
                    cword <= l0c_rdata;
                    lane <= 2'd0;
                    state <= D_WR;
                end

                D_WR: begin
                    if (wb_ack_i) begin
                        if (wb_err_i) begin
                            err_q <= 1'b1;
                            state <= D_END;
                        end else if (lane == 2'd3) begin
                            state <= D_ADV;
                        end else begin
                            lane <= lane + 2'd1;
                        end
                    end
                end

                D_ADV: begin
                    if (c0 > 16'd1) begin
                        c0 <= c0 - 16'd1;
                        src <= src + {16'b0, s0};
                        dst <= dst + {16'b0, d0};
                        state <= dir ? D_L0_RD : D_RD;
                    end else if (c1 > 16'd1) begin
                        c0 <= n0;
                        c1 <= c1 - 16'd1;
                        b1_s <= b1_s + {16'b0, s1};
                        src <= b1_s + {16'b0, s1};
                        b1_d <= b1_d + {16'b0, d1};
                        dst <= b1_d + {16'b0, d1};
                        state <= dir ? D_L0_RD : D_RD;
                    end else if (c2 > 16'd1) begin
                        c0 <= n0;
                        c1 <= n1;
                        c2 <= c2 - 16'd1;
                        b2_s <= b2_s + {16'b0, s2};
                        b1_s <= b2_s + {16'b0, s2};
                        src  <= b2_s + {16'b0, s2};
                        b2_d <= b2_d + {16'b0, d2};
                        b1_d <= b2_d + {16'b0, d2};
                        dst <= b2_d + {16'b0, d2};
                        state <= dir ? D_L0_RD : D_RD;
                    end else begin
                        done_q <= 1'b1;
                        state <= D_IDLE;
                    end
                end

                D_END: begin
                    done_q <= 1'b1;
                    state <= D_IDLE;
                end

                default: state <= D_IDLE;
            endcase
        end
    end

    // Wishbone master
    always_comb begin
        wb_cyc_o = 1'b0;
        wb_stb_o = 1'b0;
        wb_we_o = 1'b0;
        wb_adr_o = 32'b0;
        wb_dat_o = 32'b0;
        wb_sel_o = 4'hF;

        case (state)
            D_RD: begin
                wb_cyc_o = 1'b1;
                wb_stb_o = 1'b1;
                wb_adr_o = src;
            end
            D_WR: begin
                wb_cyc_o = 1'b1;
                wb_stb_o = 1'b1;
                wb_we_o = 1'b1;
                wb_adr_o = dst + {28'b0, lane, 2'b00};
                case (lane)
                    2'd0: wb_dat_o = cword[31:0];
                    2'd1: wb_dat_o = cword[63:32];
                    2'd2: wb_dat_o = cword[95:64];
                    default: wb_dat_o = cword[127:96];
                endcase
            end
            default: ;
        endcase
    end

    // L0 端口
    assign l0a_we = (state == D_L0_WR) && (target == 2'd0);
    assign l0a_addr = dst[L0A_AW+1:2];
    assign l0a_wdata = rd_data;

    assign l0b_we = (state == D_L0_WR) && (target == 2'd1);
    assign l0b_addr = dst[L0B_AW+1:2];
    assign l0b_wdata = rd_data;

    assign l0c_re = (state == D_L0_RD);
    assign l0c_addr = src[L0C_AW+3:4];

    assign done = done_q;
    assign err = err_q;
endmodule
