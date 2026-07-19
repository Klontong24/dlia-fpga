// tb_reset_sync.v - Testbench for reset_sync.
`timescale 1ns/1ps

module tb_reset_sync;

    localparam real CLK_PERIOD_NS = 10.0;

    reg clk    = 1'b0;
    reg arst_n = 1'b0;

    always #(CLK_PERIOD_NS/2.0) clk = ~clk;

    wire srst_n2, srst_n3;

    reset_sync #(.STAGES(2)) dut2 (
        .clk         (clk),
        .async_rst_n (arst_n),
        .sync_rst_n  (srst_n2)
    );

    reset_sync #(.STAGES(3)) dut3 (
        .clk         (clk),
        .async_rst_n (arst_n),
        .sync_rst_n  (srst_n3)
    );

    integer errors = 0;

    task check(input cond, input [255:0] msg);
    begin
        if (!cond) begin
            errors = errors + 1;
            $display("[%0t]   FAIL: %0s", $time, msg);
        end else begin
            $display("[%0t]   ok  : %0s", $time, msg);
        end
    end
    endtask

    initial begin

        arst_n = 1'b0;
        repeat (4) @(posedge clk);
        #1;
        check(srst_n2 === 1'b0, "STAGES=2: sync_rst_n LOW while async asserted");
        check(srst_n3 === 1'b0, "STAGES=3: sync_rst_n LOW while async asserted");

        @(negedge clk);
        arst_n = 1'b1;

        @(posedge clk); #1;
        check(srst_n2 === 1'b0, "STAGES=2: still LOW after 1 clk (expect deassert at 2)");
        check(srst_n3 === 1'b0, "STAGES=3: still LOW after 1 clk");

        @(posedge clk); #1;
        check(srst_n2 === 1'b1, "STAGES=2: deasserts exactly at clk edge #2");
        check(srst_n3 === 1'b0, "STAGES=3: still LOW after 2 clk");

        @(posedge clk); #1;
        check(srst_n3 === 1'b1, "STAGES=3: deasserts exactly at clk edge #3");

        repeat (5) @(posedge clk); #1;
        check(srst_n2 === 1'b1 && srst_n3 === 1'b1,
              "both stay HIGH while async stays HIGH");

        @(posedge clk);
        #2;
        arst_n = 1'b0;
        #1;
        check(srst_n2 === 1'b0, "STAGES=2: asynchronous assert (no clk needed)");
        check(srst_n3 === 1'b0, "STAGES=3: asynchronous assert (no clk needed)");

        $display("");
        $display("==================== tb_reset_sync ====================");
        if (errors == 0) $display("  STATUS: PASS  (all checks passed)");
        else             $display("  STATUS: FAIL  (%0d error(s))", errors);
        $display("=======================================================");
        $finish;
    end

    initial begin
        #10_000;
        $display("[%0t] TIMEOUT — test did not finish", $time);
        $finish;
    end

endmodule
