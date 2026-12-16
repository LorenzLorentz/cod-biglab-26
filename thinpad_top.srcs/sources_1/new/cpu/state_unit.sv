// 状态维护单元: 一个隐式 32 位寄存器 (SACC 用)
// 复位清零; we 在 cpu_top 里用 MEM 退休条件门控, 保证异常/停顿时不提交
module state_unit (
    input logic clk,
    input logic rst,
    input logic we,
    input logic [31:0] wdata,
    output logic [31:0] q
);
    always_ff @(posedge clk) begin
        if (rst)
            q <= 32'b0;
        else if (we)
            q <= wdata;
    end
endmodule
