// Copyright (c) 2015-2016 Alex Forencich
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.

`timescale 1 ns / 1 ps

// Wishbone 3 port arbiter
module wb_arbiter_3 #(
    parameter DATA_WIDTH = 32,
    parameter ADDR_WIDTH = 32,
    parameter SELECT_WIDTH = (DATA_WIDTH / 8),
    parameter ARB_TYPE_ROUND_ROBIN = 0,
    parameter ARB_LSB_HIGH_PRIORITY = 1,
    parameter ARB_IDLE_BYPASS = 0
) (
    input logic clk,
    input logic rst,

    input logic [ADDR_WIDTH-1:0] wbm0_adr_i,
    input logic [DATA_WIDTH-1:0] wbm0_dat_i,
    output logic [DATA_WIDTH-1:0] wbm0_dat_o,
    input logic wbm0_we_i,
    input logic [SELECT_WIDTH-1:0] wbm0_sel_i,
    input logic [2:0] wbm0_cti_i,
    input logic wbm0_stb_i,
    output logic wbm0_ack_o,
    output logic wbm0_err_o,
    output logic wbm0_rty_o,
    input logic wbm0_cyc_i,

    input logic [ADDR_WIDTH-1:0] wbm1_adr_i,
    input logic [DATA_WIDTH-1:0] wbm1_dat_i,
    output logic [DATA_WIDTH-1:0] wbm1_dat_o,
    input logic wbm1_we_i,
    input logic [SELECT_WIDTH-1:0] wbm1_sel_i,
    input logic [2:0] wbm1_cti_i,
    input logic wbm1_stb_i,
    output logic wbm1_ack_o,
    output logic wbm1_err_o,
    output logic wbm1_rty_o,
    input logic wbm1_cyc_i,

    input logic [ADDR_WIDTH-1:0] wbm2_adr_i,
    input logic [DATA_WIDTH-1:0] wbm2_dat_i,
    output logic [DATA_WIDTH-1:0] wbm2_dat_o,
    input logic wbm2_we_i,
    input logic [SELECT_WIDTH-1:0] wbm2_sel_i,
    input logic [2:0] wbm2_cti_i,
    input logic wbm2_stb_i,
    output logic wbm2_ack_o,
    output logic wbm2_err_o,
    output logic wbm2_rty_o,
    input logic wbm2_cyc_i,

    output logic [ADDR_WIDTH-1:0] wbs_adr_o,
    input logic [DATA_WIDTH-1:0] wbs_dat_i,
    output logic [DATA_WIDTH-1:0] wbs_dat_o,
    output logic wbs_we_o,
    output logic [SELECT_WIDTH-1:0] wbs_sel_o,
    output logic [2:0] wbs_cti_o,
    output logic wbs_stb_o,
    input logic wbs_ack_i,
    input logic wbs_err_i,
    input logic wbs_rty_i,
    output logic wbs_cyc_o
);

    logic [3:0] request;
    logic [3:0] grant;
    logic grant_valid;

    assign request[0] = wbm0_cyc_i;
    assign request[1] = wbm1_cyc_i;
    assign request[2] = wbm2_cyc_i;
    assign request[3] = 1'b0;

    logic idle_bypass;
    assign idle_bypass = ARB_IDLE_BYPASS && !rst && !grant_valid;

    logic wbm0_sel;
    logic wbm1_sel;
    logic wbm2_sel;
    assign wbm0_sel = (grant[0] & grant_valid) || (idle_bypass && request == 4'b0001);
    assign wbm1_sel = (grant[1] & grant_valid) || (idle_bypass && request == 4'b0010);
    assign wbm2_sel = (grant[2] & grant_valid) || (idle_bypass && request == 4'b0100);

    assign wbm0_dat_o = wbs_dat_i;
    assign wbm0_ack_o = wbs_ack_i & wbm0_sel;
    assign wbm0_err_o = wbs_err_i & wbm0_sel;
    assign wbm0_rty_o = wbs_rty_i & wbm0_sel;

    assign wbm1_dat_o = wbs_dat_i;
    assign wbm1_ack_o = wbs_ack_i & wbm1_sel;
    assign wbm1_err_o = wbs_err_i & wbm1_sel;
    assign wbm1_rty_o = wbs_rty_i & wbm1_sel;

    assign wbm2_dat_o = wbs_dat_i;
    assign wbm2_ack_o = wbs_ack_i & wbm2_sel;
    assign wbm2_err_o = wbs_err_i & wbm2_sel;
    assign wbm2_rty_o = wbs_rty_i & wbm2_sel;

    assign wbs_adr_o = wbm0_sel ? wbm0_adr_i :
        wbm1_sel ? wbm1_adr_i :
        wbm2_sel ? wbm2_adr_i :
        {ADDR_WIDTH{1'b0}};

    assign wbs_dat_o = wbm0_sel ? wbm0_dat_i :
        wbm1_sel ? wbm1_dat_i :
        wbm2_sel ? wbm2_dat_i :
        {DATA_WIDTH{1'b0}};

    assign wbs_we_o = wbm0_sel ? wbm0_we_i : wbm1_sel ? wbm1_we_i : wbm2_sel ? wbm2_we_i : 1'b0;

    assign wbs_sel_o = wbm0_sel ? wbm0_sel_i :
        wbm1_sel ? wbm1_sel_i :
        wbm2_sel ? wbm2_sel_i :
        {SELECT_WIDTH{1'b0}};

    assign wbs_cti_o = wbm0_sel ? wbm0_cti_i :
        wbm1_sel ? wbm1_cti_i :
        wbm2_sel ? wbm2_cti_i :
        3'b000;

    assign wbs_stb_o = wbm0_sel ? wbm0_stb_i : wbm1_sel ? wbm1_stb_i : wbm2_sel ? wbm2_stb_i : 1'b0;

    assign wbs_cyc_o = (wbm0_sel && wbm0_cyc_i) ||
        (wbm1_sel && wbm1_cyc_i) ||
        (wbm2_sel && wbm2_cyc_i);

    arbiter #(
        .PORTS(4),
        .ARB_TYPE_ROUND_ROBIN(ARB_TYPE_ROUND_ROBIN),
        .ARB_BLOCK(1),
        .ARB_BLOCK_ACK(0),
        .ARB_LSB_HIGH_PRIORITY(ARB_LSB_HIGH_PRIORITY)
    ) arb_inst (
        .clk(clk),
        .rst(rst),
        .request(request),
        .acknowledge(),
        .grant(grant),
        .grant_valid(grant_valid),
        .grant_encoded()
    );

endmodule
