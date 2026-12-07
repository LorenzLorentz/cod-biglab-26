module video_pattern #(
    parameter int HSIZE = 800,
    parameter int VSIZE = 600
) (
    input logic [11:0] x,
    input logic [11:0] y,
    input logic [7:0] frame,
    input logic [1:0] mode,
    output logic [2:0] red,
    output logic [2:0] green,
    output logic [1:0] blue
);
    localparam int BAR_W = HSIZE / 8;
    localparam logic [11:0] XMAX = 12'(HSIZE - 1);
    localparam logic [11:0] YMAX = 12'(VSIZE - 1);
    localparam logic [11:0] BAND_H = 12'(VSIZE / 3);
    localparam logic [11:0] RAMP_H = 12'(VSIZE / 12);

    function automatic logic [7:0] color_bar(input logic [11:0] px);
        logic [2:0] idx;
        idx = 3'(px / BAR_W);
        return {{3{~idx[1]}}, {3{~idx[2]}}, {2{~idx[0]}}};
    endfunction

    function automatic logic [7:0] ramp(input logic [11:0] px, input logic [1:0] channel);
        logic [2:0] l3;
        logic [1:0] l2;
        l3 = 3'(px / BAR_W);
        l2 = 2'(px / (2 * BAR_W));
        case (channel)
            2'd0: return {l3, 3'b000, 2'b00};
            2'd1: return {3'b000, l3, 2'b00};
            2'd2: return {3'b000, 3'b000, l2};
            default: return {l3, l3, l2};
        endcase
    endfunction

    function automatic logic [7:0] checkerboard(input logic [11:0] px, input logic [11:0] py);
        return (px[5] ^ py[5]) ? 8'hff : 8'h00;
    endfunction

    logic [7:0] rgb;
    logic [11:0] xs;
    logic [11:0] xor_v;

    always_comb begin
        xs = x + {4'b0, frame};
        xor_v = xs ^ y;
        case (mode)
            2'd0: begin // 测试卡
                if (x == 12'd0 || x == XMAX || y == 12'd0 || y == YMAX) rgb = 8'b111_000_00;
                else if (y < BAND_H) rgb = color_bar(x);
                else if (y < 2 * BAND_H) rgb = ramp(x, 2'((y - BAND_H) / RAMP_H));
                else rgb = checkerboard(x, y);
            end
            2'd1: rgb = color_bar(x); // 彩条
            2'd2: rgb = checkerboard(x, y); // 棋盘格
            default: rgb = {xor_v[7:5], xor_v[6:4], xor_v[8:7]}; // XOR 花纹
        endcase
    end

    assign {red, green, blue} = rgb;
endmodule
