module sram_controller #(
    parameter int DATA_WIDTH = 32,
    parameter int ADDR_WIDTH = 32,

    parameter int SRAM_ADDR_WIDTH = 20,
    parameter int SRAM_DATA_WIDTH = 32,

    localparam int SRAM_BYTES = SRAM_DATA_WIDTH / 8,
    localparam int SRAM_BYTE_WIDTH = $clog2(SRAM_BYTES)
) (
    // clk and reset
    input wire clk_i,
    input wire rst_i,

    // wishbone slave interface
    input wire wb_cyc_i,
    input wire wb_stb_i, // master想要发送请求
    input wire [2:0] wb_cti_i,
    input wire wb_rd_next_i, // 读应答时下一 SRAM 地址有效
    output logic wb_ack_o, // slave完成请求
    input wire [ADDR_WIDTH-1:0] wb_adr_i, // master想要读写的地址
    input wire [DATA_WIDTH-1:0] wb_dat_i, // 写数据, wb_rd_next_i 有效时传下一 SRAM 字节地址
    output logic [DATA_WIDTH-1:0] wb_dat_o, // master从slave读取的数据
    input wire [DATA_WIDTH/8-1:0] wb_sel_i, // 字节使能, 和sram相同
    input wire wb_we_i, // master想要读还是写, 0代表读, 1代表写

    // sram interface
    output logic [SRAM_ADDR_WIDTH-1:0] sram_addr,
    inout wire [SRAM_DATA_WIDTH-1:0] sram_data,
    output logic sram_ce_n, // 使用 SRAM 时, 需要保证 base_ram_ce_n=0
    output logic sram_oe_n, // 输出使能, 对于读操作, 需要保证 base_ram_oe_n=0; 对于写操作, 需要保证 base_ram_oe_n=1
    output logic sram_we_n, // 写入使能, 读操作对应 base_ram_we_n=1, 写操作对应 base_ram_we_n=0
    output logic [SRAM_BYTES-1:0] sram_be_n // 字节使能, 目的是实现部分写入, 例如只想写入四个字节其中一个, 就把相应位设置为 0
);

    // TODO: 实现 SRAM 控制器
    // 内部状态
    logic [SRAM_DATA_WIDTH-1:0] sram_data_i;
    logic [SRAM_DATA_WIDTH-1:0] sram_data_o;
    logic sram_data_t; // 1 表示高阻(读模式), 0 表示驱动(写模式)

    assign sram_data = sram_data_t ? 'z : sram_data_o;
    assign sram_data_i = sram_data;

    // 状态定义
    typedef enum logic [2:0] {
        ST_IDLE = 3'b000,
        ST_READ = 3'b001,
        ST_WRITE = 3'b010,
        ST_WRITE_2 = 3'b011,
        ST_PREFETCH = 3'b100
    } state_t;

    state_t state;
    state_t next_state;

    // classic 读的下一字提前读一拍, 总线空闲时保留数据和地址
    logic prefetch_valid;
    logic [DATA_WIDTH-1:0] prefetch_data;
    wire wb_req = wb_cyc_i && wb_stb_i;
    wire wb_incr = (wb_cti_i == 3'b010);
    wire classic_read = wb_req && !wb_we_i && (wb_cti_i == 3'b000);
    wire [SRAM_ADDR_WIDTH-1:0] word_addr = wb_adr_i[SRAM_ADDR_WIDTH+SRAM_BYTE_WIDTH-1:SRAM_BYTE_WIDTH];
    wire prefetch_hit = classic_read && (word_addr == sram_addr) &&
                        ((state == ST_PREFETCH) || ((state == ST_IDLE) && prefetch_valid));
    wire prefetch = (((state == ST_READ) && classic_read) || prefetch_hit) && !(&sram_addr);

    // stage1: 状态更新
    always_ff @(posedge clk_i) begin
        if (rst_i) begin
            state <= ST_IDLE;
            prefetch_valid <= 1'b0;
        end else begin
            state <= next_state;
            if (state == ST_PREFETCH) begin
                prefetch_data <= sram_data_i;
                prefetch_valid <= !wb_req;
            end else if (wb_req) begin
                prefetch_valid <= 1'b0;
            end
        end
    end

    // stage2: 次态逻辑
    always_comb begin
        next_state = state;

        case (state)
            ST_IDLE, ST_PREFETCH: begin
                if (prefetch_hit && !wb_rd_next_i) begin
                    if (prefetch) next_state = ST_PREFETCH;
                    else next_state = ST_IDLE;
                end else if (wb_req && !wb_we_i) next_state = ST_READ;
                else if ((state == ST_IDLE) && wb_req) next_state = ST_WRITE;
                else next_state = ST_IDLE;
            end

            ST_READ: begin
                if (wb_req && (wb_incr || wb_rd_next_i)) next_state = ST_READ;
                else if (prefetch) next_state = ST_PREFETCH;
                else next_state = ST_IDLE;
            end

            ST_WRITE: begin
                if (wb_req && wb_we_i) next_state = ST_WRITE_2;
                else next_state = ST_IDLE;
            end

            ST_WRITE_2: begin
                if (wb_req && wb_incr) next_state = ST_WRITE;
                else next_state = ST_IDLE;
            end

            default: begin
                next_state = ST_IDLE;
            end
        endcase
    end

    always_ff @(posedge clk_i) begin
        if (rst_i) begin
            sram_addr <= '0;
        end else if (((state == ST_READ) || prefetch_hit) && wb_req && wb_rd_next_i) begin
            sram_addr <= wb_dat_i[SRAM_ADDR_WIDTH+SRAM_BYTE_WIDTH-1:SRAM_BYTE_WIDTH];
        end else if (prefetch || (((state == ST_READ) || (state == ST_WRITE_2)) && wb_req && wb_incr)) begin
            // 当前拍应答的同时准备下一字的地址
            sram_addr <= sram_addr + 1'b1;
        end else if (((state == ST_IDLE) || (state == ST_PREFETCH)) && wb_req) begin
            sram_addr <= word_addr;
        end
    end

    // stage3: 输出逻辑
    wire ram_read = (state == ST_READ) || (state == ST_PREFETCH);
    wire ram_write = (state == ST_WRITE) || (state == ST_WRITE_2);
    assign sram_ce_n = !(ram_read || ram_write);
    assign sram_oe_n = !ram_read;
    assign sram_we_n = (state != ST_WRITE_2);
    assign sram_be_n = ((state == ST_READ) || ram_write) ? ~wb_sel_i : '0;
    assign sram_data_t = !ram_write;
    assign sram_data_o = wb_dat_i;

    assign wb_dat_o = ram_read ? sram_data_i : (prefetch_hit ? prefetch_data : '0);
    assign wb_ack_o = wb_req && ((state == ST_READ) || prefetch_hit || (state == ST_WRITE_2));
endmodule
