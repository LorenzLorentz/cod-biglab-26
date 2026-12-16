// 纯组合新指令单元 (custom-0, opcode 7'b0001011)
// funct3: 000 ROTL / 001 ROTR / 010 MIN / 011 MAX / 100 MINU / 101 MAXU / 110 POPCNT / 111 BITREV
// 注意: sig_gen 的 use_rs1/use_rs2 要准确; 结果复用 alu_result 通道, 不需要改 WB 和前递
module comb_unit (
    input logic [31:0] a,
    input logic [31:0] b,
    input logic [2:0] op,
    output logic [31:0] result
);
    logic [4:0] sh;
    logic [31:0] rotl_res, rotr_res, popcnt, bitrev;

    assign sh = b[4:0];

    always_comb begin
        // sh==0 时 32-sh 会变成 32, 显式分支避免依赖超宽移位行为
        if (sh == 5'd0) begin
            rotl_res = a;
            rotr_res = a;
        end else begin
            rotl_res = (a << sh) | (a >> (6'd32 - {1'b0, sh}));
            rotr_res = (a >> sh) | (a << (6'd32 - {1'b0, sh}));
        end
    end

    always_comb begin
        popcnt = 32'b0;
        for (int i = 0; i < 32; i++) popcnt = popcnt + {31'b0, a[i]};
        for (int i = 0; i < 32; i++) bitrev[i] = a[31-i];
    end

    always_comb begin
        case (op)
            3'd0: result = rotl_res;
            3'd1: result = rotr_res;
            3'd2: result = ($signed(a) < $signed(b)) ? a : b;
            3'd3: result = ($signed(a) < $signed(b)) ? b : a;
            3'd4: result = (a < b) ? a : b;
            3'd5: result = (a < b) ? b : a;
            3'd6: result = popcnt;
            default: result = bitrev;
        endcase
    end
endmodule
