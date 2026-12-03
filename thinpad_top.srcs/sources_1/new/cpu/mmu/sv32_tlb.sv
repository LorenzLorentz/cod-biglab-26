module sv32_tlb (
    input logic clk_i,
    input logic rst_i,
    input logic flush_i,

    input logic [19:0] vpn_i,
    output logic hit_o,
    output logic [31:0] pte_o,
    output logic superpage_o,

    input logic fill_i,
    input logic [19:0] fill_vpn_i,
    input logic [31:0] fill_pte_i,
    input logic fill_superpage_i
);
    localparam int ENTRIES = 4;
    logic [ENTRIES-1:0] valid;
    logic [19:0] vpn[ENTRIES];
    logic [31:0] pte[ENTRIES];
    logic [ENTRIES-1:0] superpage;
    logic [$clog2(ENTRIES)-1:0] next_entry;

    // 4 MiB 页只比较高 10 位 VPN, 4 KiB 页比较完整 VPN
    always_comb begin
        hit_o = 1'b0;
        pte_o = '0;
        superpage_o = 1'b0;
        for (int i = 0; i < ENTRIES; i++) begin
            if (!flush_i && valid[i] && vpn[i][19:10] == vpn_i[19:10]
                && (superpage[i] || vpn[i][9:0] == vpn_i[9:0])) begin
                hit_o = 1'b1;
                pte_o = pte[i];
                superpage_o = superpage[i];
            end
        end
    end

    // 轮换替换表项, 同拍失效优先于回填
    always_ff @(posedge clk_i) begin
        if (rst_i || flush_i) begin
            valid <= '0;
            next_entry <= '0;
        end else if (fill_i) begin
            valid[next_entry] <= 1'b1;
            vpn[next_entry] <= fill_vpn_i;
            pte[next_entry] <= fill_pte_i;
            superpage[next_entry] <= fill_superpage_i;
            next_entry <= next_entry + 1'b1;
        end
    end
endmodule
