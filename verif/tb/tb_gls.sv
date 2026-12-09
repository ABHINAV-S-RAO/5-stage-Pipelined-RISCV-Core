`timescale 1ns/1ps
// Pin-only (black-box) testbench for gate-level simulation of riscv_core
// (post-Genus netlist or post-Innovus netlist with optional SDF).
//
// Plusargs:
//   +hex=<file>          program image (one 32-bit word per line, first word at MEM_BASE)
//   +tohost=<hex addr>   address of the 'tohost' symbol; a store there ends the test:
//                        value 1 = PASS, (code << 1) | 1 = FAIL with code
//   +max_cycles=<n>      timeout (default 10,000,000)
//   +half_period=<ns>    clock half-period in ns (default 5.0 -> 100 MHz)
//   +vcd                 dump waves to waves.vcd
module tb_gls;
    parameter [31:0] MEM_BASE  = 32'h8000_0000;
    parameter        MEM_BYTES = 1 << 20;

    real half_period = 5.0;
    reg  clk = 1'b0;
    reg  rst = 1'b0;   // active low
    always #(half_period) clk = ~clk;

    wire [31:0] imem_addr, imem_rdata;
    wire        dmem_re;
    wire [3:0]  dmem_we;
    wire [31:0] dmem_addr, dmem_wdata, dmem_rdata;

    // No parameter override here: synthesized/PnR netlists omit module parameters.
    riscv_core dut (
        .clk       (clk),
        .rst       (rst),
        .imem_addr (imem_addr),
        .imem_rdata(imem_rdata),
        .dmem_re   (dmem_re),
        .dmem_we   (dmem_we),
        .dmem_addr (dmem_addr),
        .dmem_wdata(dmem_wdata),
        .dmem_rdata(dmem_rdata)
    );

    tb_memory #(.BASE(MEM_BASE), .BYTES(MEM_BYTES)) mem (
        .clk       (clk),
        .imem_addr (imem_addr),
        .imem_rdata(imem_rdata),
        .dmem_re   (dmem_re),
        .dmem_we   (dmem_we),
        .dmem_addr (dmem_addr),
        .dmem_wdata(dmem_wdata),
        .dmem_rdata(dmem_rdata)
    );

`ifdef SDF_FILE
    initial begin
        $sdf_annotate(`SDF_FILE, dut);
    end
`endif

    reg [31:0] tohost_addr;
    reg [63:0] max_cycles;
    reg [63:0] cycles = 0;

    initial begin
        if ($value$plusargs("half_period=%f", half_period)) ;
        if (!$value$plusargs("tohost=%h", tohost_addr)) begin
            $display("[tb] ERROR: +tohost=<hex addr> is required");
            $finish;
        end
        if (!$value$plusargs("max_cycles=%d", max_cycles))
            max_cycles = 64'd10_000_000;
        if ($test$plusargs("vcd")) begin
            $dumpfile("waves.vcd");
            $dumpvars(0, tb_gls);
        end

        repeat (5) @(posedge clk);
        rst <= 1'b1;
    end

    reg [31:0] tohost_value   = 32'b0;
    reg        tohost_seen    = 1'b0;
    reg [1:0]  drain_cnt      = 2'd0;
    reg        finish_pending = 1'b0;
    reg        test_pass      = 1'b0;
    reg [31:0] test_code      = 32'b0;

    always @(posedge clk) if (rst && !finish_pending) begin
        cycles <= cycles + 1;

        if (!tohost_seen && (|dmem_we) && (dmem_addr === tohost_addr)) begin
            tohost_value <= dmem_wdata;
            tohost_seen  <= 1'b1;
            drain_cnt    <= 2'd0;
        end else if (tohost_seen) begin
            if (drain_cnt == 2'd1) begin
                finish_pending <= 1'b1;
                test_pass      <= (tohost_value === 32'd1);
                test_code      <= tohost_value >> 1;
            end else begin
                drain_cnt <= drain_cnt + 2'd1;
            end
        end else if (cycles >= max_cycles) begin
            $display("[tb] TIMEOUT after %0d cycles", cycles);
            finish_pending <= 1'b1;
            test_pass      <= 1'b0;
            test_code      <= 32'hffff_ffff;
        end
    end

    always @(negedge clk) if (finish_pending) begin
        $display("[STATS] cycles=%0d", cycles);
        if (test_pass)
            $display("[tb] PASS");
        else
            $display("[tb] FAIL (code %0d)", test_code);
        $finish;
    end
endmodule
