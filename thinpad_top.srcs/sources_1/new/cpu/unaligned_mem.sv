// 非对齐访存状态机 (ULD.W / UST.W, custom-3 opcode 7'b1111011)
// off==0 单拍; off!=0 拆两拍, 第二拍地址 base+4
// load : {word1, word0} >> (8*off)
// store: 两拍字节掩码写, 不需要读-改-写 (总线/dcache 支持逐字节 sel)
// enable 只在取指/fence 等总线等待或多周期 EX 停顿时为 0, 中间拍不会前进
module unaligned_mem (
    input logic clk,
    input logic rst,
    input logic active,
    input logic enable,
    input logic we,
    input logic [31:0] addr,
    input logic [31:0] wdata,
    input logic mem_ready,
    input logic [31:0] mem_rdata,
    input logic mem_fault,
    output logic last_beat,
    output logic [31:0] bus_addr,
    output logic [31:0] bus_wdata,
    output logic [3:0] bus_sel,
    output logic [31:0] load_data
);
    logic [1:0] off;
    logic two_beats;
    logic beat;
    logic [31:0] lo_word;
    logic [63:0] pair_shifted;

    assign off = addr[1:0];
    assign two_beats = (off != 2'b00);
    assign last_beat = !two_beats || beat;

    always_comb begin
        bus_addr = {addr[31:2], 2'b00} + (beat ? 32'd4 : 32'd0);
        bus_wdata = 32'b0;
        bus_sel = 4'b1111;
        if (we) begin
            if (!two_beats) begin
                bus_wdata = wdata;
            end else if (!beat) begin
                bus_wdata = wdata << {off, 3'b000};
                bus_sel = 4'b1111 << off;
            end else begin
                bus_wdata = wdata >> (6'd32 - {off, 3'b000});
                bus_sel = 4'b1111 >> (3'd4 - {1'b0, off});
            end
        end
    end

    always_comb begin
        pair_shifted = {mem_rdata, lo_word} >> {off, 3'b000};
        load_data = two_beats ? pair_shifted[31:0] : mem_rdata;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            beat <= 1'b0;
            lo_word <= 32'b0;
        end else if (!active) begin
            beat <= 1'b0;
        end else if (enable && mem_ready) begin
            if (mem_fault || last_beat) begin
                beat <= 1'b0;
            end else begin
                beat <= 1'b1;
                if (!we)
                    lo_word <= mem_rdata;
            end
        end
    end
endmodule
