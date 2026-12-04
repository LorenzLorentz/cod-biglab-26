module sv32_wb_channel #(
    parameter bit INSTRUCTION = 1'b0
) (
    input logic clk_i,
    input logic rst_i,
    input logic tlb_flush_i,
    input logic [31:0] satp_i,
    input logic [1:0] priv_i, // 本次取指或访存的有效特权级
    input logic sum_i,
    input logic mxr_i,

    input logic [31:0] probe_vaddr_i,
    input logic [1:0] probe_priv_i,
    input logic probe_we_i,
    input logic context_valid_i,
    output logic probe_valid_o,
    output logic [31:0] probe_paddr_o,
    output logic [31:0] result_paddr_o,

    input logic req_i,
    input logic [31:0] vaddr_i,
    input logic we_i,
    input logic [3:0] sel_i,
    input logic [31:0] wdata_i,
    output logic [31:0] rdata_o,
    output logic ready_o,
    output logic page_fault_o,
    output logic access_fault_o,
    output logic idle_o,
    input logic cpu_step_i,

    output logic wb_req_o, // 同时驱动 Wishbone 的 CYC 和 STB
    output logic [31:0] wb_adr_o,
    output logic wb_we_o,
    output logic [3:0] wb_sel_o,
    output logic [31:0] wb_dat_o,
    input logic [31:0] wb_dat_i,
    input logic wb_ack_i,
    input logic wb_err_i
);
    typedef enum logic [2:0] {
        IDLE,
        READ_PTE,
        CHECK_PTE,
        ACCESS,
        DONE,
        PAGE_FAULT,
        ACCESS_FAULT
    } state_t;
    state_t state;

    // 锁存
    logic [31:0] vaddr_q;
    logic [31:0] wdata_q;
    logic [31:0] pte_q;
    logic [3:0] sel_q;
    logic we_q;
    logic user_q;
    logic sum_q;
    logic mxr_q;
    logic root_level_q;
    logic [33:0] paddr_q;

    // pte 解析
    logic pte_v;
    logic pte_r;
    logic pte_w;
    logic pte_x;
    logic pte_u;
    logic leaf;

    always_comb begin
        pte_v = pte_q[0];
        pte_r = pte_q[1];
        pte_w = pte_q[2];
        pte_x = pte_q[3];
        pte_u = pte_q[4];
        leaf = pte_r || pte_x;
    end

    // 权限检查
    function automatic logic permitted(input logic [31:0] entry, input logic user_mode,
        input logic write_access, input logic sum, input logic mxr);
        logic privilege_ok;
        logic access_ok;
        privilege_ok = user_mode ? entry[4] : (!entry[4] || (sum && !INSTRUCTION));
        access_ok = INSTRUCTION ? entry[3] : (write_access ? entry[2] : (entry[1] || (mxr && entry[3])));
        return privilege_ok && access_ok;
    endfunction

    function automatic logic [33:0] physical_addr(input logic [31:0] entry,
        input logic large_page, input logic [31:0] va);
        return large_page ? {entry[31:20], va[21:0]} : {entry[31:10], va[11:0]};
    endfunction

    logic leaf_ok;
    assign leaf_ok = pte_v && !(pte_w && !pte_r) && leaf
        && permitted(pte_q, user_q, we_q, sum_q, mxr_q)
        && (!root_level_q || pte_q[19:10] == 0);

    logic probe_hit;
    logic [31:0] probe_pte;
    logic probe_superpage;
    logic probe_translated;
    assign probe_translated = satp_i[31] && probe_priv_i != 2'b11;
    assign probe_valid_o = !probe_translated || (context_valid_i && probe_hit
        && permitted(probe_pte, probe_priv_i == 2'b00, probe_we_i, sum_i, mxr_i));
    assign probe_paddr_o = probe_translated
        ? 32'(physical_addr(probe_pte, probe_superpage, probe_vaddr_i)) : probe_vaddr_i;
    // 返回地址跟随已锁存的总线事务, 不受下一次 CPU 查询影响.
    assign result_paddr_o = paddr_q[31:0];

    logic tlb_hit;
    logic [31:0] tlb_pte;
    logic tlb_superpage;
    logic refill_walk;

    sv32_tlb u_tlb (
        .clk_i(clk_i),
        .rst_i(rst_i),
        .flush_i(tlb_flush_i),
        .vpn_i(vaddr_i[31:12]),
        .hit_o(tlb_hit),
        .pte_o(tlb_pte),
        .superpage_o(tlb_superpage),
        .probe_vpn_i(probe_vaddr_i[31:12]),
        .probe_hit_o(probe_hit),
        .probe_pte_o(probe_pte),
        .probe_superpage_o(probe_superpage),
        .fill_i(state == CHECK_PTE && refill_walk && leaf_ok),
        .fill_vpn_i(vaddr_q[31:12]),
        .fill_pte_i(pte_q),
        .fill_superpage_i(root_level_q)
    );

    // 只回填本次未命中的遍历. 中途失效后, 即使旧请求稍后完成也不能回填
    always_ff @(posedge clk_i) begin
        if (rst_i) refill_walk <= 1'b0;
        else if (state == IDLE && req_i) refill_walk <= !tlb_hit;
        else if (tlb_flush_i) refill_walk <= 1'b0;
    end

    // 总线信号
    assign wb_req_o = (state == READ_PTE) || (state == ACCESS);
    assign wb_adr_o = paddr_q[31:0]; // ThinPAD 只使用物理地址的低 32 位
    assign wb_we_o = (state == ACCESS) && we_q;
    assign wb_sel_o = (state == ACCESS) ? sel_q : 4'b1111;
    assign wb_dat_o = wdata_q;

    assign page_fault_o = (state == PAGE_FAULT);
    assign access_fault_o = (state == ACCESS_FAULT);
    assign ready_o = !req_i || (state == DONE) || page_fault_o || access_fault_o;
    assign idle_o = (state == IDLE);

    // 状态机
    always_ff @(posedge clk_i) begin
        if (rst_i) begin
            state <= IDLE;
            rdata_o <= '0;
        end else begin
            case (state)
                IDLE: if (req_i) begin
                    vaddr_q <= vaddr_i;
                    wdata_q <= wdata_i;
                    sel_q <= sel_i;
                    we_q <= we_i;
                    user_q <= (priv_i == 2'b00);
                    sum_q <= sum_i;
                    mxr_q <= mxr_i;
                    rdata_o <= '0;
                    if (satp_i[31] && priv_i != 2'b11) begin
                        if (tlb_hit) begin
                            // 命中后仍按本次请求的特权级和访问类型检查叶子项
                            root_level_q <= tlb_superpage;
                            pte_q <= tlb_pte;
                            state <= CHECK_PTE;
                        end else begin
                            root_level_q <= 1'b1;
                            paddr_q <= {satp_i[21:0], vaddr_i[31:22], 2'b00};
                            state <= READ_PTE;
                        end
                    end else begin
                        paddr_q <= {2'b00, vaddr_i};
                        state <= ACCESS;
                    end
                end

                READ_PTE: begin
                    if (wb_err_i) begin
                        state <= ACCESS_FAULT;
                    end else if (wb_ack_i) begin
                        pte_q <= wb_dat_i;
                        state <= CHECK_PTE;
                    end
                end

                // 检查页表项时释放总线, 下一次访问可以读下级页表或目标地址
                // 按实验要求跳过 A/D 位更新, 忽略 G 和 RSW
                CHECK_PTE: begin
                    if (!pte_v || (pte_w && !pte_r)) begin
                        state <= PAGE_FAULT;
                    end else if (leaf) begin
                        if (!leaf_ok) begin
                            state <= PAGE_FAULT;
                        end else begin
                            paddr_q <= physical_addr(pte_q, root_level_q, vaddr_q);
                            state <= ACCESS;
                        end
                    end else if (!root_level_q || pte_u) begin
                        state <= PAGE_FAULT; // 最后一级必须是叶子项, 非叶子项的 U 位必须为 0
                    end else begin
                        root_level_q <= 1'b0;
                        paddr_q <= {pte_q[31:10], vaddr_q[21:12], 2'b00};
                        state <= READ_PTE;
                    end
                end

                ACCESS: begin
                    if (wb_err_i) begin
                        state <= ACCESS_FAULT;
                    end else if (wb_ack_i) begin
                        rdata_o <= wb_dat_i;
                        state <= DONE;
                    end
                end

                DONE, PAGE_FAULT, ACCESS_FAULT: if (cpu_step_i) state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
