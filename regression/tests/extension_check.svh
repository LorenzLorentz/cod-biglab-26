// 只读观察 exam 的四个单元。算术结果、异常现场、内存数据由汇编独立比较。
int md_starts, md_consumes, acc_writes;
bit md_waited, acc_waited, acc_dependency, unary_after_load;
bit [3:0] load_offsets, store_offsets;
bit split_load, split_store;
bit [1:0] fault_load, fault_store;

always @(posedge clk) if (!rst && !dut.sys_rst && !written) begin
    if (dut.u_cpu.md_start) md_starts <= md_starts + 1;
    if (dut.u_cpu.md_consume) md_consumes <= md_consumes + 1;
    if (dut.u_cpu.md_hold) begin
        md_waited <= 1;
        if (dut.u_cpu.ex_mem.state_we) acc_waited <= 1;
    end
    if (dut.u_cpu.u_state_unit.we) begin
        if (!dut.cpu_step || dut.u_cpu.trap_taken)
            $fatal(1, "SACC committed on stall/trap pc=%08x", pc_mem);
        acc_writes <= acc_writes + 1;
    end
    if (dut.cpu_step && dut.u_cpu.state_hazard && !dut.u_cpu.mem_redirect_taken)
        acc_dependency <= 1;

    // 前一条 load 恰好写入 POPCNT / BITREV 未使用的 rs2，不能误报相关。
    if (dut.cpu_step && dut.u_cpu.id_ex.mem_req && !dut.u_cpu.id_ex.mem_we &&
        dut.u_cpu.if_id.valid && dut.u_cpu.if_id.inst[6:0] == 7'h0b &&
        dut.u_cpu.if_id.inst[14:13] == 2'b11 && !dut.u_cpu.if_id_flush &&
        dut.u_cpu.id_ex.rd != 0 && dut.u_cpu.id_ex.rd == dut.u_cpu.if_id.inst[24:20] &&
        dut.u_cpu.id_ex.rd != dut.u_cpu.if_id.inst[19:15]) begin
        if (dut.u_cpu.load_use_hazard) $fatal(1, "unexpected unary rs2 load-use stall");
        unary_after_load <= 1;
    end

    // 两拍访问使用 MEM 的握手，不能只统计整条指令退休的最后一拍。
    if (dut.u_cpu.u_active && dut.cpu_mem_step && dut.u_cpu.mem_ready) begin
        if (dut.u_cpu.mem_fault_now) begin
            if (dut.cpu_mem_we) fault_store[dut.u_cpu.u_unaligned_mem.beat] <= 1;
            else fault_load[dut.u_cpu.u_unaligned_mem.beat] <= 1;
        end else begin
            if (dut.cpu_mem_we)
                store_offsets[dut.u_cpu.ex_mem.alu_result[1:0]] <= 1;
            else
                load_offsets[dut.u_cpu.ex_mem.alu_result[1:0]] <= 1;
            if (!dut.u_cpu.u_last_beat) begin
                if (dut.cpu_step) $fatal(1, "split access retired early pc=%08x", pc_mem);
                if (dut.cpu_mem_we) split_store <= 1;
                else split_load <= 1;
            end
        end
    end
end

task automatic check_extensions(input string test_name);
    case (test_name)
        "comb": if (!unary_after_load) $fatal(1, "missing load -> unused rs2");
        "muldiv": begin
            if (!md_waited || md_starts == 0 || md_starts != md_consumes)
                $fatal(1, "muldiv start=%0d consume=%0d stall=%0b", md_starts, md_consumes, md_waited);
            $display("muldiv start/consume=%0d/%0d", md_starts, md_consumes);
        end
        "sacc": begin
            if (!acc_dependency || !acc_waited || acc_writes != 36)
                $fatal(1, "SACC writes=%0d expected=36 dependency=%b waiting=%b",
                       acc_writes, acc_dependency, acc_waited);
            $display("SACC writes=%0d, dependency and multicycle hold observed", acc_writes);
        end
        "unaligned": if (!split_load || !split_store || load_offsets != 4'hf || store_offsets != 4'hf)
            $fatal(1, "ULD/UST offsets=%b/%b split=%b/%b", load_offsets, store_offsets, split_load, split_store);
        "unaligned_fault": if (fault_load != 2'b11 || fault_store != 2'b11)
            $fatal(1, "ULD/UST faulting beats=%b/%b", fault_load, fault_store);
        default: ;
    endcase
endtask
