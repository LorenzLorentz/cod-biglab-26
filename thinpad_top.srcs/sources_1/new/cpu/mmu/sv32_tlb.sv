module sv32_tlb (
    input logic clk_i,
    input logic rst_i,
    input logic flush_i,

    input logic [19:0] vpn_i,
    output logic hit_o,
    output logic [31:0] pte_o,
    output logic superpage_o,

    input logic [19:0] probe_vpn_i,
    output logic probe_hit_o,
    output logic [31:0] probe_pte_o,
    output logic probe_superpage_o,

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
    typedef struct packed {
        logic hit;
        logic [31:0] leaf;
        logic large_page;
    } lookup_t;

    function automatic lookup_t lookup(input logic [19:0] key);
        lookup_t result;
        result = '0;
        for (int i = 0; i < ENTRIES; i++) begin
            if (valid[i] && vpn[i][19:10] == key[19:10]
                && (superpage[i] || vpn[i][9:0] == key[9:0])) begin
                result = {1'b1, pte[i], superpage[i]};
            end
        end
        return result;
    endfunction

    always_comb begin
        {hit_o, pte_o, superpage_o} = lookup(vpn_i);
        if (flush_i) hit_o = 1'b0;
        // 当前拍提交的访存可消费旧翻译, 时钟沿后两个查询端同时失效.
        {probe_hit_o, probe_pte_o, probe_superpage_o} = lookup(probe_vpn_i);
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
