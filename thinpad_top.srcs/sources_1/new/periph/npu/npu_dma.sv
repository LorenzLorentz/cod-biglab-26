module npu_dma #(
    parameter int L0A_AW = 7,
    parameter int L0B_AW = 7,
    parameter int L0C_AW = 9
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
    output logic [2:0] wb_cti_o,
    output logic wb_rd_next_o,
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

    input logic l0_ready,
    output logic l0_req,
    output logic l0_target,

    output logic busy,
    output logic done,
    output logic err
);
    // 寄存器偏移
    localparam [5:0] R_SRC = 6'h00;
    localparam [5:0] R_DST = 6'h04;
    localparam [5:0] R_CNT = 6'h08;
    localparam [5:0] R_SSTR = 6'h0C;
    localparam [5:0] R_DSTR = 6'h10;
    localparam [5:0] R_SD2 = 6'h14;
    localparam [5:0] R_CFG = 6'h18;
    localparam [5:0] R_CMD = 6'h1C;
    localparam [5:0] R_STA = 6'h20;

    // 配置寄存器
    logic [31:0] src_q, dst_q;
    logic [11:0] n0_m1, n1_m1;
    logic [7:0] n2_m1;
    logic [15:0] s0_q, s1_q, d0_q, d1_q, s2_q, d2_q;
    logic [3:0] cfg_q;
    logic done_q, err_q;
    logic start_pend; // CMD 已写, 等 store buffer 排空后启动

    // 状态机
    // 状态定义
    typedef enum logic [3:0] {
        D_IDLE,
        D_RD, // 发内存读; ack 拍同时写 L0 并推进循环
        D_L0_WR, // L0 写口被 MMIO 占用时, 暂存数据等下一拍写
        D_L0_RD, // 发 L0C 读 (ready-valid)
        D_L0_RD_WAIT, // 收 L0C 读数据
        D_WR, // 4 个 32bit 内存写
        D_GAP, // 释放总线, 允许 CPU 插入访问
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
    logic [1:0] target;
    logic [1:0] lane;
    logic [5:0] beat_count;
    logic rd_burst;
    logic c_pending, c_prefetched;
    logic [31:0] c_last;

    assign busy = (state != D_IDLE);
    assign cfg_rdata = {29'b0, err_q, done_q, busy};

    wire start = start_pend && (state == D_IDLE);
    wire cfg_bad = cfg_q[0] ? ((cfg_q[2:1] != 2'd2) || !cfg_q[3])
        : ((cfg_q[2:1] == 2'd2) || cfg_q[3]);

    logic last_elem;
    logic [31:0] src_nxt, dst_nxt;
    logic [15:0] c0_nxt, c1_nxt, c2_nxt;
    logic [31:0] b1s_nxt, b2s_nxt, b1d_nxt, b2d_nxt;
    always_comb begin
        src_nxt = src;
        dst_nxt = dst;
        c0_nxt = c0;
        c1_nxt = c1;
        c2_nxt = c2;
        b1s_nxt = b1_s;
        b2s_nxt = b2_s;
        b1d_nxt = b1_d;
        b2d_nxt = b2_d;
        last_elem = 1'b0;

        if (c0 > 16'd1) begin
            c0_nxt = c0 - 16'd1;
            src_nxt = src + {16'b0, s0};
            dst_nxt = dst + {16'b0, d0};
        end else if (c1 > 16'd1) begin
            c0_nxt = n0;
            c1_nxt = c1 - 16'd1;
            b1s_nxt = b1_s + {16'b0, s1};
            src_nxt = b1_s + {16'b0, s1};
            b1d_nxt = b1_d + {16'b0, d1};
            dst_nxt = b1_d + {16'b0, d1};
        end else if (c2 > 16'd1) begin
            c0_nxt = n0;
            c1_nxt = n1;
            c2_nxt = c2 - 16'd1;
            b2s_nxt = b2_s + {16'b0, s2};
            b1s_nxt = b2_s + {16'b0, s2};
            src_nxt = b2_s + {16'b0, s2};
            b2d_nxt = b2_d + {16'b0, d2};
            b1d_nxt = b2_d + {16'b0, d2};
            dst_nxt = b2_d + {16'b0, d2};
        end else begin
            last_elem = 1'b1;
        end
    end

    // 同一片 SRAM 最多连续传 64 字, 跨片时重新起拍
    wire [31:0] wr_addr = dst + {28'b0, lane, 2'b00};
    wire rd_more = (src[31:23] == 9'h100) && (src[31:22] == src_nxt[31:22]) &&
                   !(&beat_count) && !last_elem;
    wire rd_incr = rd_more && (src_nxt == src + 32'd4);
    assign wb_rd_next_o = (state == D_RD) && rd_more && l0_ready;
    wire wr_sram = (wr_addr[31:23] == 9'h100);
    // lane 2 写完时读下一行, 最后一个 lane 单独保留给总线
    wire c_prefetch = (state == D_WR) && (lane == 2'd2) && wb_ack_i && !wb_err_i && !last_elem;
    wire wr_chain = c_prefetched && (dst_nxt == wr_addr + 32'd4);
    wire wr_incr = ((lane != 2'd3) || wr_chain) && !(&wr_addr[21:2]) && !(&beat_count);

    always_comb begin
        wb_cti_o = 3'b000;
        if (state == D_RD) begin
            if (rd_incr) wb_cti_o = 3'b010;
            else if (rd_burst) wb_cti_o = 3'b111;
        end else if ((state == D_WR) && wr_sram) begin
            wb_cti_o = wr_incr ? 3'b010 : 3'b111;
        end
    end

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
            start_pend <= 1'b0;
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
            target <= 2'd0;
            lane <= 2'd0;
            beat_count <= '0;
            rd_burst <= 1'b0;
            c_pending <= 1'b0;
            c_prefetched <= 1'b0;
            c_last <= '0;
        end else begin
            c_pending <= c_prefetch && l0c_ready;
            if (c_pending) cword <= l0c_rdata;
            if ((state == D_WR) && (lane == 2'd2) && wb_ack_i) begin
                c_last <= cword[127:96];
                c_prefetched <= c_prefetch && l0c_ready;
            end
            if (((state == D_RD) || (state == D_WR)) && wb_ack_i) begin
                beat_count <= beat_count + 1'b1;
                rd_burst <= rd_incr;
            end else if ((state != D_RD) && (state != D_WR) && (state != D_L0_WR || !rd_burst)) begin
                beat_count <= '0;
                rd_burst <= 1'b0;
            end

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
                    R_CMD: if (cfg_wdata[0] && (state == D_IDLE)) start_pend <= 1'b1;
                    R_STA: if (cfg_wdata[1]) done_q <= 1'b0;
                    default: ;
                endcase
            end

            case (state)
                D_IDLE: begin
                    if (start) begin
                        start_pend <= 1'b0;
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
                    if (wb_ack_i || wb_err_i) begin
                        if (wb_err_i) begin
                            err_q <= 1'b1;
                            state <= D_END;
                        end else if (l0_ready) begin
                            if (last_elem) begin
                                done_q <= 1'b1;
                                state <= D_IDLE;
                            end else begin
                                src <= src_nxt;
                                dst <= dst_nxt;
                                c0 <= c0_nxt;
                                c1 <= c1_nxt;
                                c2 <= c2_nxt;
                                b1_s <= b1s_nxt;
                                b2_s <= b2s_nxt;
                                b1_d <= b1d_nxt;
                                b2_d <= b2d_nxt;
                                if (&beat_count) state <= D_GAP;
                            end
                        end else begin
                            rd_data <= wb_dat_i;
                            state <= D_L0_WR;
                        end
                    end
                end

                D_L0_WR: begin
                    if (l0_ready) begin
                        if (last_elem) begin
                            done_q <= 1'b1;
                            state <= D_IDLE;
                        end else begin
                            src <= src_nxt;
                            dst <= dst_nxt;
                            c0 <= c0_nxt;
                            c1 <= c1_nxt;
                            c2 <= c2_nxt;
                            b1_s <= b1s_nxt;
                            b2_s <= b2s_nxt;
                            b1_d <= b1d_nxt;
                            b2_d <= b2d_nxt;
                            state <= D_RD;
                        end
                    end
                end

                D_L0_RD: begin
                    if (l0c_ready) state <= D_L0_RD_WAIT;
                end

                D_L0_RD_WAIT: begin
                    cword <= l0c_rdata;
                    lane <= 2'd0;
                    state <= D_WR;
                end

                D_WR: begin
                    if (wb_ack_i || wb_err_i) begin
                        if (wb_err_i) begin
                            err_q <= 1'b1;
                            state <= D_END;
                        end else if (lane == 2'd3) begin
                            if (last_elem) begin
                                done_q <= 1'b1;
                                state <= D_IDLE;
                            end else begin
                                src <= src_nxt;
                                dst <= dst_nxt;
                                c0 <= c0_nxt;
                                c1 <= c1_nxt;
                                c2 <= c2_nxt;
                                b1_s <= b1s_nxt;
                                b2_s <= b2s_nxt;
                                b1_d <= b1d_nxt;
                                b2_d <= b2d_nxt;
                                if (c_prefetched) begin
                                    lane <= 2'd0;
                                    if ((&beat_count) || (&wr_addr[21:2])) state <= D_GAP;
                                end else begin
                                    state <= D_L0_RD;
                                end
                            end
                        end else begin
                            lane <= lane + 2'd1;
                            if (wr_sram && !wr_incr) state <= D_GAP;
                        end
                    end
                end

                D_GAP: begin
                    if (target == 2'd2) state <= D_WR;
                    else state <= D_RD;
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
                wb_dat_o = src_nxt; // 读拍复用写数据线传下一 SRAM 地址
            end
            D_L0_WR: wb_cyc_o = rd_burst; // 等 L0 腾出写口时保留 burst, 暂停 STB
            D_WR: begin
                wb_cyc_o = 1'b1;
                wb_stb_o = 1'b1;
                wb_we_o = 1'b1;
                wb_adr_o = wr_addr;
                case (lane)
                    2'd0: wb_dat_o = cword[31:0];
                    2'd1: wb_dat_o = cword[63:32];
                    2'd2: wb_dat_o = cword[95:64];
                    default: wb_dat_o = c_last;
                endcase
            end
            default: ;
        endcase
    end

    // L0 端口
    wire dir0_ack = (state == D_RD) && wb_ack_i && l0_ready && !wb_err_i;
    wire dir0_hold = (state == D_L0_WR) && l0_ready;
    wire dir0_wr = dir0_ack || dir0_hold;

    assign l0a_we = (target == 2'd0) && dir0_wr;
    assign l0a_addr = dst[L0A_AW+1:2];
    assign l0a_wdata = (state == D_L0_WR) ? rd_data : wb_dat_i;

    assign l0b_we = (target == 2'd1) && dir0_wr;
    assign l0b_addr = dst[L0B_AW+1:2];
    assign l0b_wdata = (state == D_L0_WR) ? rd_data : wb_dat_i;

    assign l0c_re = (state == D_L0_RD) || c_prefetch;
    assign l0c_addr = c_prefetch ? src_nxt[L0C_AW+3:4] : src[L0C_AW+3:4];

    assign l0_req = ((state == D_RD) && wb_ack_i && !wb_err_i) || (state == D_L0_WR);
    assign l0_target = target[0];

    assign done = done_q;
    assign err = err_q;
endmodule
