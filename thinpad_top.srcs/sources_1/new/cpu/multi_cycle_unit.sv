// 多周期 ALU: 标准 RV32M
// opcode 0110011, funct7 0000001, funct3 = MUL/MULH/MULHSU/MULHU/DIV/DIVU/REM/REMU
// 握手: start 在 IDLE 锁存操作数; busy 期间 cpu_top 冻结流水线;
// done 拍 result 有效, consume 拍结果被取走并回到 IDLE; flush 丢弃未完成计算
// 易错点: 64 拍乘法计数器要 6 位; 除法余数要 33 位; 除 0 与 INT_MIN/-1 按规范显式处理
module multi_cycle_unit (
    input logic clk,
    input logic rst,
    input logic start,
    input logic flush,
    input logic consume,
    input logic [2:0] op,
    input logic [31:0] a,
    input logic [31:0] b,
    output logic busy,
    output logic done,
    output logic [31:0] result
);
    typedef enum logic [1:0] {S_IDLE, S_MUL, S_DIV, S_DONE} state_t;
    state_t state;

    logic [2:0] op_q;
    logic [31:0] result_q;

    logic [63:0] mac, mcand, mplier;
    logic [5:0] mul_cnt;

    logic [32:0] rem;
    logic [31:0] quot, div_a, div_b;
    logic div_neg_q, div_neg_r;
    logic [5:0] div_cnt;

    logic [63:0] mac_n, mcand_n, mplier_n;
    logic [32:0] rem_shift, rem_n;
    logic [31:0] quot_n, div_a_n;
    logic [63:0] a64_start, b64_start;
    logic [31:0] abs_a_start, abs_b_start;
    logic signed_div;

    assign busy = (state != S_IDLE);
    assign done = (state == S_DONE);
    assign result = result_q;

    always_comb begin
        // 乘法: 两个 64 位扩展操作数做移位加, 模 2^64 的低 64 位即正确积
        mac_n = mplier[0] ? (mac + mcand) : mac;
        mcand_n = mcand << 1;
        mplier_n = mplier >> 1;

        // 除法: 恢复余数法
        rem_shift = {rem[31:0], div_a[31]};
        if (rem_shift >= {1'b0, div_b}) begin
            rem_n = rem_shift - {1'b0, div_b};
            quot_n = {quot[30:0], 1'b1};
        end else begin
            rem_n = rem_shift;
            quot_n = {quot[30:0], 1'b0};
        end
        div_a_n = {div_a[30:0], 1'b0};

        a64_start = (op == 3'b011) ? {32'b0, a} : {{32{a[31]}}, a};
        b64_start = ((op == 3'b010) || (op == 3'b011)) ? {32'b0, b} : {{32{b[31]}}, b};

        signed_div = (op == 3'b100) || (op == 3'b110);
        abs_a_start = (signed_div && a[31]) ? (~a + 32'd1) : a;
        abs_b_start = (signed_div && b[31]) ? (~b + 32'd1) : b;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= S_IDLE;
            op_q <= 3'b0;
            result_q <= 32'b0;
            mac <= 64'b0;
            mcand <= 64'b0;
            mplier <= 64'b0;
            mul_cnt <= 6'b0;
            rem <= 33'b0;
            quot <= 32'b0;
            div_a <= 32'b0;
            div_b <= 32'b0;
            div_neg_q <= 1'b0;
            div_neg_r <= 1'b0;
            div_cnt <= 6'b0;
        end else if (flush) begin
            state <= S_IDLE;
            result_q <= 32'b0;
        end else begin
            case (state)
                S_IDLE: if (start) begin
                    op_q <= op;
                    if (!op[2]) begin
                        mac <= 64'b0;
                        mcand <= a64_start;
                        mplier <= b64_start;
                        mul_cnt <= 6'b0;
                        state <= S_MUL;
                    end else if (b == 32'b0) begin
                        // 除 0: 商 0xFFFFFFFF, 余数 = 被除数
                        result_q <= op[1] ? a : 32'hFFFF_FFFF;
                        state <= S_DONE;
                    end else begin
                        rem <= 33'b0;
                        quot <= 32'b0;
                        div_a <= abs_a_start;
                        div_b <= abs_b_start;
                        div_neg_q <= signed_div && (a[31] ^ b[31]);
                        div_neg_r <= signed_div && a[31];
                        div_cnt <= 6'b0;
                        state <= S_DIV;
                    end
                end

                S_MUL: begin
                    mac <= mac_n;
                    mcand <= mcand_n;
                    mplier <= mplier_n;
                    if (mul_cnt == 6'd63) begin
                        result_q <= (op_q == 3'b000) ? mac_n[31:0] : mac_n[63:32];
                        state <= S_DONE;
                    end else begin
                        mul_cnt <= mul_cnt + 6'd1;
                    end
                end

                S_DIV: begin
                    rem <= rem_n;
                    quot <= quot_n;
                    div_a <= div_a_n;
                    if (div_cnt == 6'd31) begin
                        if (op_q[1])
                            result_q <= div_neg_r ? (~rem_n[31:0] + 32'd1) : rem_n[31:0];
                        else
                            result_q <= div_neg_q ? (~quot_n + 32'd1) : quot_n;
                        state <= S_DONE;
                    end else begin
                        div_cnt <= div_cnt + 6'd1;
                    end
                end

                S_DONE: if (consume) state <= S_IDLE;
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
