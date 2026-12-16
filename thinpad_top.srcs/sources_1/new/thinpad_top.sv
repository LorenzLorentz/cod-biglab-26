`default_nettype none
// 保留完整 CPU。注释下一行即可恢复原 Cache 容量、NPU 和视频。
`define COD68_EXAM_LITE

module thinpad_top (
    input wire clk_50M,     // 50MHz 时钟输入
    input wire clk_11M0592, // 11.0592MHz 时钟输入（备用，可不用）

    input wire push_btn,  // BTN5 按钮开关，带消抖电路，按下时为 1
    input wire reset_btn, // BTN6 复位按钮，带消抖电路，按下时为 1

    input  wire [ 3:0] touch_btn,  // BTN1~BTN4，按钮开关，按下时为 1
    input  wire [31:0] dip_sw,     // 32 位拨码开关，拨到“ON”时为 1
    output wire [15:0] leds,       // 16 位 LED，输出时 1 点亮
    output wire [ 7:0] dpy0,       // 数码管低位信号，包括小数点，输出 1 点亮
    output wire [ 7:0] dpy1,       // 数码管高位信号，包括小数点，输出 1 点亮

    // CPLD 串口控制器信号
    output wire uart_rdn,        // 读串口信号，低有效
    output wire uart_wrn,        // 写串口信号，低有效
    input  wire uart_dataready,  // 串口数据准备好
    input  wire uart_tbre,       // 发送数据标志
    input  wire uart_tsre,       // 数据发送完毕标志

    // BaseRAM 信号
    inout wire [31:0] base_ram_data,  // BaseRAM 数据，低 8 位与 CPLD 串口控制器共享
    output wire [19:0] base_ram_addr,  // BaseRAM 地址
    output wire [3:0] base_ram_be_n,  // BaseRAM 字节使能，低有效。如果不使用字节使能，请保持为 0
    output wire base_ram_ce_n,  // BaseRAM 片选，低有效
    output wire base_ram_oe_n,  // BaseRAM 读使能，低有效
    output wire base_ram_we_n,  // BaseRAM 写使能，低有效

    // ExtRAM 信号
    inout wire [31:0] ext_ram_data,  // ExtRAM 数据
    output wire [19:0] ext_ram_addr,  // ExtRAM 地址
    output wire [3:0] ext_ram_be_n,  // ExtRAM 字节使能，低有效。如果不使用字节使能，请保持为 0
    output wire ext_ram_ce_n,  // ExtRAM 片选，低有效
    output wire ext_ram_oe_n,  // ExtRAM 读使能，低有效
    output wire ext_ram_we_n,  // ExtRAM 写使能，低有效

    // 直连串口信号
    output wire txd,  // 直连串口发送端
    input  wire rxd,  // 直连串口接收端

    // Flash 存储器信号，参考 JS28F640 芯片手册
    output wire [22:0] flash_a,  // Flash 地址，a0 仅在 8bit 模式有效，16bit 模式无意义
    inout wire [15:0] flash_d,  // Flash 数据
    output wire flash_rp_n,  // Flash 复位信号，低有效
    output wire flash_vpen,  // Flash 写保护信号，低电平时不能擦除、烧写
    output wire flash_ce_n,  // Flash 片选信号，低有效
    output wire flash_oe_n,  // Flash 读使能信号，低有效
    output wire flash_we_n,  // Flash 写使能信号，低有效
    output wire flash_byte_n, // Flash 8bit 模式选择，低有效。在使用 flash 的 16 位模式时请设为 1

    // USB 控制器信号，参考 SL811 芯片手册
    output wire sl811_a0,
    // inout  wire [7:0] sl811_d,     // USB 数据线与网络控制器的 dm9k_sd[7:0] 共享
    output wire sl811_wr_n,
    output wire sl811_rd_n,
    output wire sl811_cs_n,
    output wire sl811_rst_n,
    output wire sl811_dack_n,
    input  wire sl811_intrq,
    input  wire sl811_drq_n,

    // 网络控制器信号，参考 DM9000A 芯片手册
    output wire dm9k_cmd,
    inout wire [15:0] dm9k_sd,
    output wire dm9k_iow_n,
    output wire dm9k_ior_n,
    output wire dm9k_cs_n,
    output wire dm9k_pwrst_n,
    input wire dm9k_int,

    // 图像输出信号
    output wire [2:0] video_red,    // 红色像素，3 位
    output wire [2:0] video_green,  // 绿色像素，3 位
    output wire [1:0] video_blue,   // 蓝色像素，2 位
    output wire       video_hsync,  // 行同步（水平同步）信号
    output wire       video_vsync,  // 场同步（垂直同步）信号
    output wire       video_clk,    // 像素时钟输出
    output wire       video_de      // 行数据有效信号，用于区分消隐区
);

    /* =========== Demo code begin =========== */

    logic locked, clk_cpu, clk_20M;
    pll_example clock_gen (
        // Clock in ports
        .clk_in1(clk_50M),  // 外部时钟输入
        // Clock out ports
        .clk_out1(clk_cpu),  // 时钟输出 1，频率在 IP 配置界面中设置
        .clk_out2(clk_20M),  // 时钟输出 2，频率在 IP 配置界面中设置
        // Status and control signals
        .reset(reset_btn),  // PLL 复位输入
        .locked(locked)  // PLL 锁定指示输出，"1"表示时钟稳定，
                        // 后级电路复位信号应当由它生成（见下）
    );

    logic reset_of_clk_cpu;
    always_ff @(posedge clk_cpu or negedge locked) begin
        if (~locked) reset_of_clk_cpu <= 1'b1;
        else reset_of_clk_cpu <= 1'b0;
    end

    /* =========== Demo code end =========== */

    // 时钟和重置信号
    wire sys_clk = clk_cpu;
    wire sys_rst = reset_of_clk_cpu;

    // cpu
    logic cpu_inst_req;
    logic [31:0] cpu_inst_addr;
    logic [31:0] cpu_inst_data;
    logic cpu_inst_ready;
    logic cpu_inst_page_fault;
    logic cpu_inst_access_fault;

    logic cpu_mem_req;
    logic [31:0] cpu_mem_addr;
    logic [31:0] cpu_mem_wdata;
    logic [31:0] cpu_mem_rdata;
    logic cpu_mem_we;
    logic [3:0] cpu_mem_sel;
    logic cpu_mem_ready;
    logic cpu_mem_page_fault;
    logic cpu_mem_access_fault;

    logic [31:0] cpu_satp;
    logic [1:0] cpu_inst_priv;
    logic [1:0] cpu_mem_priv;
    logic cpu_mstatus_sum;
    logic cpu_mstatus_mxr;
    logic cpu_fence_i_flush;
    logic cpu_sfence_vma_flush;
    logic cpu_sb_empty;
    logic cpu_icache_busy;
    logic cpu_step;
    logic cpu_mem_step;

    logic timer_irq;
    logic uart_rx_irq;

    cpu_top u_cpu (
        .clk(sys_clk),
        .rst(sys_rst),
        .inst_req(cpu_inst_req),
        .inst_addr(cpu_inst_addr),
        .inst_data(cpu_inst_data),
        .inst_ready(cpu_inst_ready),
        .inst_page_fault(cpu_inst_page_fault),
        .inst_access_fault(cpu_inst_access_fault),
        .mem_req(cpu_mem_req),
        .mem_addr(cpu_mem_addr),
        .mem_wdata(cpu_mem_wdata),
        .mem_rdata(cpu_mem_rdata),
        .mem_we(cpu_mem_we),
        .mem_sel(cpu_mem_sel),
        .mem_ready(cpu_mem_ready),
        .mem_page_fault(cpu_mem_page_fault),
        .mem_access_fault(cpu_mem_access_fault),
        .satp(cpu_satp),
        .inst_priv(cpu_inst_priv),
        .mem_priv(cpu_mem_priv),
        .mstatus_sum(cpu_mstatus_sum),
        .mstatus_mxr(cpu_mstatus_mxr),
        .fence_i_flush(cpu_fence_i_flush),
        .sfence_vma_flush(cpu_sfence_vma_flush),
        .timer_irq(timer_irq),
        .external_irq(uart_rx_irq),
        .sb_empty(cpu_sb_empty),
        .cpu_step_o(cpu_step),
        .mem_step_o(cpu_mem_step),
        .icache_idle(!cpu_icache_busy)
    );

    // I-Cache
    logic inst_probe_valid;
    logic [31:0] inst_probe_paddr;
    logic [31:0] inst_result_paddr;
    logic wb_inst_req;
    logic [31:0] wb_inst_addr;
    logic [31:0] wb_inst_rdata;
    logic wb_inst_ready;
    logic wb_inst_page_fault;
    logic wb_inst_access_fault;
    logic wb_inst_idle;

`ifdef COD68_EXAM_LITE
    icache #(.INDEX_BITS(5)) u_icache (
`else
    icache u_icache (
`endif
        .clk(sys_clk),
        .rst(sys_rst),
        .satp_i(cpu_satp),
        .probe_valid_i(inst_probe_valid),
        .probe_paddr_i(inst_probe_paddr),
        .result_paddr_i(inst_result_paddr),
        .cpu_step_i(cpu_step),
        .dma_write_i(npu_dma_snp_valid),
        .dma_addr_i(npu_dma_snp_addr),
        .flush_i(cpu_fence_i_flush),
        .req_i(cpu_inst_req),
        .addr_i(cpu_inst_addr),
        .rdata_o(cpu_inst_data),
        .ready_o(cpu_inst_ready),
        .page_fault_o(cpu_inst_page_fault),
        .access_fault_o(cpu_inst_access_fault),
        .wb_req_o(wb_inst_req),
        .wb_addr_o(wb_inst_addr),
        .wb_rdata_i(wb_inst_rdata),
        .wb_ready_i(wb_inst_ready),
        .wb_idle_i(wb_inst_idle),
        .wb_page_fault_i(wb_inst_page_fault),
        .wb_access_fault_i(wb_inst_access_fault),
        .busy_o(cpu_icache_busy),
        .merge_addr_o(ic_merge_addr),
        .merge_data_o(ic_merge_data),
        .merge_data_i(dc_merge_data),
        .st_req_i(dc_snoop_valid),
        .st_addr_i(dc_snoop_addr)
    );

    // D-Cache
    logic mem_probe_valid;
    logic [31:0] mem_probe_paddr;
    logic [31:0] mem_result_paddr;
    logic wb_mem_req;
    logic wb_mem_we;
    logic wb_mem_physical;
    logic [3:0] wb_mem_sel;
    logic [31:0] wb_mem_addr;
    logic [31:0] wb_mem_wdata;
    logic [31:0] wb_mem_rdata;
    logic wb_mem_ready;
    logic wb_mem_page_fault;
    logic wb_mem_access_fault;
    logic wb_mem_idle;
    logic dc_snoop_valid;
    logic [31:0] dc_snoop_addr;
    logic [31:0] ic_merge_addr;
    logic [31:0] ic_merge_data;
    logic [31:0] dc_merge_data;
    logic npu_dma_snp_valid;
    logic [31:0] npu_dma_snp_addr;
    logic [31:0] npu_dma_snp_data;

`ifdef COD68_EXAM_LITE
    dcache #(.INDEX_BITS(6)) u_dcache (
`else
    dcache u_dcache (
`endif
        .clk(sys_clk),
        .rst(sys_rst),
        .satp_i(cpu_satp),
        .probe_valid_i(mem_probe_valid),
        .probe_paddr_i(mem_probe_paddr),
        .result_paddr_i(mem_result_paddr),
        .cpu_step_i(cpu_mem_step),
        .req_i(cpu_mem_req),
        .we_i(cpu_mem_we),
        .sel_i(cpu_mem_sel),
        .addr_i(cpu_mem_addr),
        .wdata_i(cpu_mem_wdata),
        .rdata_o(cpu_mem_rdata),
        .ready_o(cpu_mem_ready),
        .page_fault_o(cpu_mem_page_fault),
        .access_fault_o(cpu_mem_access_fault),
        .wb_req_o(wb_mem_req),
        .wb_we_o(wb_mem_we),
        .wb_physical_o(wb_mem_physical),
        .wb_sel_o(wb_mem_sel),
        .wb_addr_o(wb_mem_addr),
        .wb_wdata_o(wb_mem_wdata),
        .wb_rdata_i(wb_mem_rdata),
        .wb_ready_i(wb_mem_ready),
        .wb_idle_i(wb_mem_idle),
        .wb_page_fault_i(wb_mem_page_fault),
        .wb_access_fault_i(wb_mem_access_fault),
        .sb_empty_o(cpu_sb_empty),
        .snoop_valid_o(dc_snoop_valid),
        .snoop_addr_o(dc_snoop_addr),
        .merge_addr_i(ic_merge_addr),
        .merge_data_i(ic_merge_data),
        .merge_data_o(dc_merge_data),

        // DMA 写内存 snoop
        .snp_valid_i(npu_dma_snp_valid),
        .snp_addr_i(npu_dma_snp_addr),
        .snp_data_i(npu_dma_snp_data)
    );

    // 总线
    logic wbm_cyc_o; // master -> slave: 占用总线
    logic wbm_stb_o; // master -> slave: 当前信号有效
    logic wbm_ack_i; // slave -> master: 访问成功
    logic wbm_err_i; // slave -> master: 访问失败
    logic [31:0] wbm_adr_o; // master -> slave: 访问地址
    logic [31:0] wbm_wdata_o; // master -> slave: 写入数据
    logic [31:0] wbm_rdata_i; // slave -> master: 读到的数据
    logic [3:0] wbm_sel_o; // master -> slave: 哪些字节有效
    logic wbm_we_o; // master -> slave: 读写使能, 1 写 0 读

    // NPU DMA 的 Wishbone master（第二个总线 master）
    logic npu_dma_cyc_o;
    logic npu_dma_stb_o;
    logic [2:0] npu_dma_cti_o;
    logic npu_dma_rd_next_o;
    logic npu_dma_ack_i;
    logic npu_dma_err_i;
    logic [31:0] npu_dma_adr_o;
    logic [31:0] npu_dma_wdata_o;
    logic [31:0] npu_dma_rdata_i;
    logic [3:0] npu_dma_sel_o;
    logic npu_dma_we_o;

    // 两个 master 仲裁后的总线
    logic bus_cyc_o;
    logic bus_stb_o;
    logic [2:0] bus_cti_o;
    logic bus_ack_i;
    logic bus_err_i;
    logic [31:0] bus_adr_o;
    logic [31:0] bus_wdata_o;
    logic [31:0] bus_rdata_i;
    logic [3:0] bus_sel_o;
    logic bus_we_o;

    wb_master u_wb_master (
        .clk_i(sys_clk),
        .rst_i(sys_rst),
        .sfence_vma_i(cpu_sfence_vma_flush),
        .satp_i(cpu_satp),
        .inst_priv_i(cpu_inst_priv),
        .mem_priv_i(wb_mem_physical ? 2'b11 : cpu_mem_priv),
        .mem_probe_priv_i(cpu_mem_priv),
        .mem_probe_we_i(cpu_mem_we),
        .sum_i(cpu_mstatus_sum),
        .mxr_i(cpu_mstatus_mxr),
        .inst_probe_vaddr_i(cpu_inst_addr),
        .inst_probe_valid_o(inst_probe_valid),
        .inst_probe_paddr_o(inst_probe_paddr),
        .inst_result_paddr_o(inst_result_paddr),
        .inst_req_i(wb_inst_req),
        .inst_addr_i(wb_inst_addr),
        .inst_rdata_o(wb_inst_rdata),
        .inst_ready_o(wb_inst_ready),
        .inst_page_fault_o(wb_inst_page_fault),
        .inst_access_fault_o(wb_inst_access_fault),
        .inst_idle_o(wb_inst_idle),
        .mem_probe_vaddr_i(cpu_mem_addr),
        .mem_probe_valid_o(mem_probe_valid),
        .mem_probe_paddr_o(mem_probe_paddr),
        .mem_result_paddr_o(mem_result_paddr),
        .mem_req_i(wb_mem_req),
        .mem_we_i(wb_mem_we),
        .mem_sel_i(wb_mem_sel),
        .mem_addr_i(wb_mem_addr),
        .mem_wdata_i(wb_mem_wdata),
        .mem_rdata_o(wb_mem_rdata),
        .mem_ready_o(wb_mem_ready),
        .mem_page_fault_o(wb_mem_page_fault),
        .mem_access_fault_o(wb_mem_access_fault),
        .mem_idle_o(wb_mem_idle),
        .wb_cyc_o(wbm_cyc_o),
        .wb_stb_o(wbm_stb_o),
        .wb_ack_i(wbm_ack_i),
        .wb_err_i(wbm_err_i),
        .wb_adr_o(wbm_adr_o),
        .wb_dat_o(wbm_wdata_o),
        .wb_dat_i(wbm_rdata_i),
        .wb_sel_o(wbm_sel_o),
        .wb_we_o(wbm_we_o)
    );

    // NPU DMA 写内存的 snoop
    assign npu_dma_snp_valid = npu_dma_we_o & npu_dma_ack_i;
    assign npu_dma_snp_addr = npu_dma_adr_o;
    assign npu_dma_snp_data = npu_dma_wdata_o;

    // video DMA 的 Wishbone master
    logic video_dma_cyc_o;
    logic video_dma_stb_o;
    logic [2:0] video_dma_cti_o;
    logic video_dma_ack_i;
    logic [31:0] video_dma_adr_o;
    logic [31:0] video_dma_wdata_o;
    logic [31:0] video_dma_rdata_i;
    logic [3:0] video_dma_sel_o;
    logic video_dma_we_o;

    // CPU, NPU DMA 与 video DMA 的总线仲裁
    wb_arbiter_3 #(
        .DATA_WIDTH(32),
        .ADDR_WIDTH(32),
        .SELECT_WIDTH(4),
        .ARB_IDLE_BYPASS(1),
        .ARB_TYPE_ROUND_ROBIN(1),
        .ARB_LSB_HIGH_PRIORITY(1)
    ) u_bus_arbiter (
        .clk(sys_clk),
        .rst(sys_rst),

        // master 0: CPU
        .wbm0_adr_i(wbm_adr_o),
        .wbm0_dat_i(wbm_wdata_o),
        .wbm0_dat_o(wbm_rdata_i),
        .wbm0_we_i (wbm_we_o),
        .wbm0_sel_i(wbm_sel_o),
        .wbm0_stb_i(wbm_stb_o),
        .wbm0_cti_i(3'b000),
        .wbm0_ack_o(wbm_ack_i),
        .wbm0_err_o(wbm_err_i),
        .wbm0_rty_o(),
        .wbm0_cyc_i(wbm_cyc_o),

        // master 1: NPU DMA
        .wbm1_adr_i(npu_dma_adr_o),
        .wbm1_dat_i(npu_dma_wdata_o),
        .wbm1_dat_o(npu_dma_rdata_i),
        .wbm1_we_i (npu_dma_we_o),
        .wbm1_sel_i(npu_dma_sel_o),
        .wbm1_stb_i(npu_dma_stb_o),
        .wbm1_cti_i(npu_dma_cti_o),
        .wbm1_ack_o(npu_dma_ack_i),
        .wbm1_err_o(npu_dma_err_i),
        .wbm1_rty_o(),
        .wbm1_cyc_i(npu_dma_cyc_o),

        // master 2: video DMA
        .wbm2_adr_i(video_dma_adr_o),
        .wbm2_dat_i(video_dma_wdata_o),
        .wbm2_dat_o(video_dma_rdata_i),
        .wbm2_we_i(video_dma_we_o),
        .wbm2_sel_i(video_dma_sel_o),
        .wbm2_stb_i(video_dma_stb_o),
        .wbm2_cti_i(video_dma_cti_o),
        .wbm2_ack_o(video_dma_ack_i),
        .wbm2_err_o(),
        .wbm2_rty_o(),
        .wbm2_cyc_i(video_dma_cyc_o),

        // 仲裁后的总线, 接 wb_mux_6
        .wbs_adr_o(bus_adr_o),
        .wbs_dat_i(bus_rdata_i),
        .wbs_dat_o(bus_wdata_o),
        .wbs_we_o (bus_we_o),
        .wbs_sel_o(bus_sel_o),
        .wbs_stb_o(bus_stb_o),
        .wbs_cti_o(bus_cti_o),
        .wbs_ack_i(bus_ack_i),
        .wbs_err_i(bus_err_i),
        .wbs_rty_i(1'b0),
        .wbs_cyc_o(bus_cyc_o)
    );

    /* =========== lab4 MUX begin =========== */
    // Wishbone MUX (Masters) => bus slaves
    logic wbs0_cyc_o;
    logic wbs0_stb_o;
    logic wbs0_ack_i;
    logic [31:0] wbs0_adr_o;
    logic [31:0] wbs0_dat_o;
    logic [31:0] wbs0_dat_i;
    logic [3:0] wbs0_sel_o;
    logic wbs0_we_o;

    logic wbs1_cyc_o;
    logic wbs1_stb_o;
    logic wbs1_ack_i;
    logic [31:0] wbs1_adr_o;
    logic [31:0] wbs1_dat_o;
    logic [31:0] wbs1_dat_i;
    logic [3:0] wbs1_sel_o;
    logic wbs1_we_o;

    logic wbs2_cyc_o;
    logic wbs2_stb_o;
    logic wbs2_ack_i;
    logic [31:0] wbs2_adr_o;
    logic [31:0] wbs2_dat_o;
    logic [31:0] wbs2_dat_i;
    logic [3:0] wbs2_sel_o;
    logic wbs2_we_o;

    logic wbs3_cyc_o;
    logic wbs3_stb_o;
    logic wbs3_ack_i;
    logic [31:0] wbs3_adr_o;
    logic [31:0] wbs3_dat_o;
    logic [31:0] wbs3_dat_i;
    logic [3:0] wbs3_sel_o;
    logic wbs3_we_o;

    logic wbs4_cyc_o;
    logic wbs4_stb_o;
    logic wbs4_ack_i;
    logic [31:0] wbs4_adr_o;
    logic [31:0] wbs4_dat_o;
    logic [31:0] wbs4_dat_i;
    logic [3:0] wbs4_sel_o;
    logic wbs4_we_o;

    logic wbs5_cyc_o;
    logic wbs5_stb_o;
    logic wbs5_ack_i;
    logic [31:0] wbs5_adr_o;
    logic [31:0] wbs5_dat_o;
    logic [31:0] wbs5_dat_i;
    logic [3:0] wbs5_sel_o;
    logic wbs5_we_o;

    wb_mux_6 wb_mux (
        .clk(sys_clk),
        .rst(sys_rst),

        // Master interface (arbitrated CPU + NPU DMA)
        .wbm_adr_i(bus_adr_o),
        .wbm_dat_i(bus_wdata_o),
        .wbm_dat_o(bus_rdata_i),
        .wbm_we_i (bus_we_o),
        .wbm_sel_i(bus_sel_o),
        .wbm_stb_i(bus_stb_o),
        .wbm_ack_o(bus_ack_i),
        .wbm_err_o(bus_err_i),
        .wbm_rty_o(),
        .wbm_cyc_i(bus_cyc_o),

        // Slave interface 0 (to BaseRAM controller)
        // Address range: 0x8000_0000 ~ 0x803F_FFFF
        .wbs0_addr    (32'h8000_0000),
        .wbs0_addr_msk(32'hFFC0_0000),

        .wbs0_adr_o(wbs0_adr_o),
        .wbs0_dat_i(wbs0_dat_i),
        .wbs0_dat_o(wbs0_dat_o),
        .wbs0_we_o (wbs0_we_o),
        .wbs0_sel_o(wbs0_sel_o),
        .wbs0_stb_o(wbs0_stb_o),
        .wbs0_ack_i(wbs0_ack_i),
        .wbs0_err_i('0),
        .wbs0_rty_i('0),
        .wbs0_cyc_o(wbs0_cyc_o),

        // Slave interface 1 (to ExtRAM controller)
        // Address range: 0x8040_0000 ~ 0x807F_FFFF
        .wbs1_addr    (32'h8040_0000),
        .wbs1_addr_msk(32'hFFC0_0000),

        .wbs1_adr_o(wbs1_adr_o),
        .wbs1_dat_i(wbs1_dat_i),
        .wbs1_dat_o(wbs1_dat_o),
        .wbs1_we_o (wbs1_we_o),
        .wbs1_sel_o(wbs1_sel_o),
        .wbs1_stb_o(wbs1_stb_o),
        .wbs1_ack_i(wbs1_ack_i),
        .wbs1_err_i('0),
        .wbs1_rty_i('0),
        .wbs1_cyc_o(wbs1_cyc_o),

        // Slave interface 2 (to UART controller)
        // Address range: 0x1000_0000 ~ 0x1000_FFFF
        .wbs2_addr    (32'h1000_0000),
        .wbs2_addr_msk(32'hFFFF_0000),

        .wbs2_adr_o(wbs2_adr_o),
        .wbs2_dat_i(wbs2_dat_i),
        .wbs2_dat_o(wbs2_dat_o),
        .wbs2_we_o (wbs2_we_o),
        .wbs2_sel_o(wbs2_sel_o),
        .wbs2_stb_o(wbs2_stb_o),
        .wbs2_ack_i(wbs2_ack_i),
        .wbs2_err_i('0),
        .wbs2_rty_i('0),
        .wbs2_cyc_o(wbs2_cyc_o),

        // Slave interface 3 (to NPU)
        // Address range: 0x2000_0000 ~ 0x2000_FFFF
        .wbs3_addr    (32'h2000_0000),
        .wbs3_addr_msk(32'hFFFF_0000),

        .wbs3_adr_o(wbs3_adr_o),
        .wbs3_dat_i(wbs3_dat_i),
        .wbs3_dat_o(wbs3_dat_o),
        .wbs3_we_o (wbs3_we_o),
        .wbs3_sel_o(wbs3_sel_o),
        .wbs3_stb_o(wbs3_stb_o),
        .wbs3_ack_i(wbs3_ack_i),
`ifdef COD68_EXAM_LITE
        .wbs3_err_i(wbs3_cyc_o && wbs3_stb_o),
`else
        .wbs3_err_i('0),
`endif
        .wbs3_rty_i('0),
        .wbs3_cyc_o(wbs3_cyc_o),

        // Slave interface 4 (to CLINT)
        // Address range: 0x0200_0000 ~ 0x0200_FFFF
        .wbs4_addr    (32'h0200_0000),
        .wbs4_addr_msk(32'hFFFF_0000),

        .wbs4_adr_o(wbs4_adr_o),
        .wbs4_dat_i(wbs4_dat_i),
        .wbs4_dat_o(wbs4_dat_o),
        .wbs4_we_o (wbs4_we_o),
        .wbs4_sel_o(wbs4_sel_o),
        .wbs4_stb_o(wbs4_stb_o),
        .wbs4_ack_i(wbs4_ack_i),
        .wbs4_err_i('0),
        .wbs4_rty_i('0),
        .wbs4_cyc_o(wbs4_cyc_o),

        // Slave interface 5 (to video registers)
        // Address range: 0x3000_0000 ~ 0x3000_0FFF
        .wbs5_addr(32'h3000_0000),
        .wbs5_addr_msk(32'hFFFF_F000),

        .wbs5_adr_o(wbs5_adr_o),
        .wbs5_dat_i(wbs5_dat_i),
        .wbs5_dat_o(wbs5_dat_o),
        .wbs5_we_o(wbs5_we_o),
        .wbs5_sel_o(wbs5_sel_o),
        .wbs5_stb_o(wbs5_stb_o),
        .wbs5_ack_i(wbs5_ack_i),
`ifdef COD68_EXAM_LITE
        .wbs5_err_i(wbs5_cyc_o && wbs5_stb_o),
`else
        .wbs5_err_i('0),
`endif
        .wbs5_rty_i('0),
        .wbs5_cyc_o(wbs5_cyc_o)
    );

    /* =========== lab4 MUX end =========== */

    /* =========== lab4 Slaves begin =========== */
    sram_controller #(
        .SRAM_ADDR_WIDTH(20),
        .SRAM_DATA_WIDTH(32)
    ) sram_controller_base (
        .clk_i(sys_clk),
        .rst_i(sys_rst),

        // Wishbone slave (to MUX)
        .wb_cyc_i(wbs0_cyc_o),
        .wb_stb_i(wbs0_stb_o),
        .wb_cti_i(bus_cti_o),
        .wb_rd_next_i(npu_dma_ack_i && npu_dma_rd_next_o),
        .wb_ack_o(wbs0_ack_i),
        .wb_adr_i(wbs0_adr_o),
        .wb_dat_i(wbs0_dat_o),
        .wb_dat_o(wbs0_dat_i),
        .wb_sel_i(wbs0_sel_o),
        .wb_we_i (wbs0_we_o),

        // To SRAM chip
        .sram_addr(base_ram_addr),
        .sram_data(base_ram_data),
        .sram_ce_n(base_ram_ce_n),
        .sram_oe_n(base_ram_oe_n),
        .sram_we_n(base_ram_we_n),
        .sram_be_n(base_ram_be_n)
    );

    sram_controller #(
        .SRAM_ADDR_WIDTH(20),
        .SRAM_DATA_WIDTH(32)
    ) sram_controller_ext (
        .clk_i(sys_clk),
        .rst_i(sys_rst),

        // Wishbone slave (to MUX)
        .wb_cyc_i(wbs1_cyc_o),
        .wb_stb_i(wbs1_stb_o),
        .wb_cti_i(bus_cti_o),
        .wb_rd_next_i(npu_dma_ack_i && npu_dma_rd_next_o),
        .wb_ack_o(wbs1_ack_i),
        .wb_adr_i(wbs1_adr_o),
        .wb_dat_i(wbs1_dat_o),
        .wb_dat_o(wbs1_dat_i),
        .wb_sel_i(wbs1_sel_o),
        .wb_we_i (wbs1_we_o),

        // To SRAM chip
        .sram_addr(ext_ram_addr),
        .sram_data(ext_ram_data),
        .sram_ce_n(ext_ram_ce_n),
        .sram_oe_n(ext_ram_oe_n),
        .sram_we_n(ext_ram_we_n),
        .sram_be_n(ext_ram_be_n)
    );

    // 串口控制器模块
    // NOTE: 如果修改系统时钟频率，也需要修改此处的时钟频率参数
    uart_controller #(
        .CLK_FREQ(50_000_000),
        .BAUD    (115200)
    ) uart_controller (
        .clk_i(sys_clk),
        .rst_i(sys_rst),

        .wb_cyc_i(wbs2_cyc_o),
        .wb_stb_i(wbs2_stb_o),
        .wb_ack_o(wbs2_ack_i),
        .wb_adr_i(wbs2_adr_o),
        .wb_dat_i(wbs2_dat_o),
        .wb_dat_o(wbs2_dat_i),
        .wb_sel_i(wbs2_sel_o),
        .wb_we_i (wbs2_we_o),

        .rx_irq_o(uart_rx_irq),

        // to UART pins
        .uart_txd_o(txd),
        .uart_rxd_i(rxd)
    );

`ifdef COD68_EXAM_LITE
    // 不发起 DMA。对已移除的 MMIO 区域，由上方 MUX 返回访问错误。
    assign npu_dma_cyc_o = 1'b0;
    assign npu_dma_stb_o = 1'b0;
    assign npu_dma_cti_o = '0;
    assign npu_dma_rd_next_o = 1'b0;
    assign npu_dma_we_o = 1'b0;
    assign npu_dma_adr_o = '0;
    assign npu_dma_wdata_o = '0;
    assign npu_dma_sel_o = '0;
    assign wbs3_ack_i = 1'b0;
    assign wbs3_dat_i = '0;
`else
    // NPU模块
    npu_top u_npu (
        .clk_i  (sys_clk),
        .rst_i  (sys_rst),

        .wb_adr_i(wbs3_adr_o),
        .wb_dat_i(wbs3_dat_o),
        .wb_dat_o(wbs3_dat_i),
        .wb_we_i (wbs3_we_o),
        .wb_sel_i(wbs3_sel_o),
        .wb_stb_i(wbs3_stb_o),
        .wb_ack_o(wbs3_ack_i),
        .wb_cyc_i(wbs3_cyc_o),
        .wb_err_o(),
        .wb_rty_o(),

        // NPU DMA 的 Wishbone master，接顶层仲裁器的 master 1
        .dma_cyc_o(npu_dma_cyc_o),
        .dma_stb_o(npu_dma_stb_o),
        .dma_cti_o(npu_dma_cti_o),
        .dma_rd_next_o(npu_dma_rd_next_o),
        .dma_we_o (npu_dma_we_o),
        .dma_adr_o(npu_dma_adr_o),
        .dma_dat_o(npu_dma_wdata_o),
        .dma_sel_o(npu_dma_sel_o),
        .dma_ack_i(npu_dma_ack_i),
        .dma_err_i(npu_dma_err_i),
        .dma_dat_i(npu_dma_rdata_i)
    );

`endif
    clint u_clint (
        .clk_i(sys_clk),
        .rst_i(sys_rst),

        .wb_cyc_i(wbs4_cyc_o),
        .wb_stb_i(wbs4_stb_o),
        .wb_ack_o(wbs4_ack_i),
        .wb_adr_i(wbs4_adr_o),
        .wb_dat_i(wbs4_dat_o),
        .wb_dat_o(wbs4_dat_i),
        .wb_sel_i(wbs4_sel_o),
        .wb_we_i (wbs4_we_o),

        .timer_irq_o(timer_irq)
    );

`ifdef COD68_EXAM_LITE
    assign video_dma_cyc_o = 1'b0;
    assign video_dma_stb_o = 1'b0;
    assign video_dma_cti_o = '0;
    assign video_dma_we_o = 1'b0;
    assign video_dma_adr_o = '0;
    assign video_dma_wdata_o = '0;
    assign video_dma_sel_o = '0;
    assign wbs5_ack_i = 1'b0;
    assign wbs5_dat_i = '0;
    assign video_red = '0;
    assign video_green = '0;
    assign video_blue = '0;
    assign video_hsync = 1'b1;
    assign video_vsync = 1'b1;
    assign video_de = 1'b0;
    assign video_clk = 1'b0;
`else
    // 视频显示
    video_top u_video (
        .clk(sys_clk),
        .rst(sys_rst),

        .wb_cyc_i(wbs5_cyc_o),
        .wb_stb_i(wbs5_stb_o),
        .wb_we_i(wbs5_we_o),
        .wb_adr_i(wbs5_adr_o),
        .wb_dat_i(wbs5_dat_o),
        .wb_sel_i(wbs5_sel_o),
        .wb_ack_o(wbs5_ack_i),
        .wb_dat_o(wbs5_dat_i),

        .vdma_cyc_o(video_dma_cyc_o),
        .vdma_stb_o(video_dma_stb_o),
        .vdma_we_o(video_dma_we_o),
        .vdma_cti_o(video_dma_cti_o),
        .vdma_adr_o(video_dma_adr_o),
        .vdma_dat_o(video_dma_wdata_o),
        .vdma_sel_o(video_dma_sel_o),
        .vdma_ack_i(video_dma_ack_i),
        .vdma_dat_i(video_dma_rdata_i),

        .video_red(video_red),
        .video_green(video_green),
        .video_blue(video_blue),
        .video_hsync(video_hsync),
        .video_vsync(video_vsync),
        .video_de(video_de),
        .video_clk(video_clk)
    );

`endif
    /* =========== lab4 Slaves end =========== */

    // The direct UART is used; keep the CPLD UART disconnected from the
    // shared low byte of BaseRAM.
    assign uart_rdn = 1'b1;
    assign uart_wrn = 1'b1;

    // Unused peripherals are put into inactive states.
    assign leds          = 16'b0;
    assign dpy0          = 8'b0;
    assign dpy1          = 8'b0;
    assign flash_a       = 23'b0;
    assign flash_d       = 16'hzzzz;
    assign flash_rp_n    = 1'b1;
    assign flash_vpen    = 1'b0;
    assign flash_ce_n    = 1'b1;
    assign flash_oe_n    = 1'b1;
    assign flash_we_n    = 1'b1;
    assign flash_byte_n  = 1'b1;
    assign sl811_a0      = 1'b0;
    assign sl811_wr_n    = 1'b1;
    assign sl811_rd_n    = 1'b1;
    assign sl811_cs_n    = 1'b1;
    assign sl811_rst_n   = 1'b1;
    assign sl811_dack_n  = 1'b1;
    assign dm9k_cmd      = 1'b0;
    assign dm9k_sd       = 16'hzzzz;
    assign dm9k_iow_n    = 1'b1;
    assign dm9k_ior_n    = 1'b1;
    assign dm9k_cs_n     = 1'b1;
    assign dm9k_pwrst_n  = 1'b1;
endmodule

`undef COD68_EXAM_LITE
