// tb_spi_master.v - Testbench for spi_master.
`timescale 1ns/1ps

module tb_spi_master;

    localparam real    CLK_PERIOD_NS = 20.0;
    localparam integer CLK_DIV       = 4;

    reg        clk     = 1'b0;
    reg        rst_n   = 1'b0;
    reg        start   = 1'b0;
    reg [7:0]  tx_byte = 8'h00;

    wire       done;
    wire [7:0] rx_byte;
    wire       busy;
    wire       sck;
    wire       mosi;

    always #(CLK_PERIOD_NS/2.0) clk = ~clk;

    reg  [7:0] slv_sh;
    reg  [7:0] slv_rx;
    wire       miso = slv_sh[7];

    always @(negedge sck) slv_sh <= {slv_sh[6:0], 1'b0};
    always @(posedge sck) slv_rx <= {slv_rx[6:0], mosi};

    integer sck_rise_cnt = 0;
    always @(posedge sck) sck_rise_cnt = sck_rise_cnt + 1;

    spi_master #(.CLK_DIV(CLK_DIV)) dut (
        .clk     (clk),
        .rst_n   (rst_n),
        .start   (start),
        .tx_byte (tx_byte),
        .done    (done),
        .rx_byte (rx_byte),
        .busy    (busy),
        .sck     (sck),
        .mosi    (mosi),
        .miso    (miso)
    );

    integer errors    = 0;
    integer done_high = 0;

    always @(posedge clk) if (done) done_high = done_high + 1;

    task automatic spi_xfer(input [7:0] mtx, input [7:0] stx);
        integer wd;
    begin
        @(negedge clk);
        slv_sh       = stx;
        slv_rx       = 8'h00;
        tx_byte      = mtx;
        sck_rise_cnt = 0;
        done_high    = 0;
        start        = 1'b1;
        @(negedge clk);
        start        = 1'b0;

        if (busy !== 1'b1) begin
            errors = errors + 1;
            $display("[%0t]   FAIL: busy not HIGH after start (mtx=%02h)", $time, mtx);
        end

        wd = 0;
        while (done !== 1'b1 && wd < 1000) begin
            @(posedge clk);
            wd = wd + 1;
        end
        if (wd >= 1000) begin
            errors = errors + 1;
            $display("[%0t]   FAIL: done never asserted (mtx=%02h)", $time, mtx);
        end

        @(posedge clk); #1;

        if (rx_byte !== stx) begin
            errors = errors + 1;
            $display("[%0t]   FAIL: rx_byte=%02h expected slave stx=%02h", $time, rx_byte, stx);
        end
        if (slv_rx !== mtx) begin
            errors = errors + 1;
            $display("[%0t]   FAIL: slave got %02h expected master mtx=%02h", $time, slv_rx, mtx);
        end
        if (sck_rise_cnt !== 8) begin
            errors = errors + 1;
            $display("[%0t]   FAIL: %0d SCK rising edges (expected 8)", $time, sck_rise_cnt);
        end
        if (busy !== 1'b0) begin
            errors = errors + 1;
            $display("[%0t]   FAIL: busy still HIGH after done", $time);
        end

        $display("[%0t]   xfer mtx=%02h stx=%02h -> rx_byte=%02h slv_rx=%02h sck_edges=%0d (done_high=%0d)",
                 $time, mtx, stx, rx_byte, slv_rx, sck_rise_cnt, done_high);
    end
    endtask

    real t_rise1, t_rise2, sck_period;
    integer measured = 0;
    always @(posedge sck) begin
        if (measured == 0) begin t_rise1 = $realtime; measured = 1; end
        else if (measured == 1) begin t_rise2 = $realtime; measured = 2; end
    end

    initial begin
        rst_n = 1'b0;
        slv_sh = 8'h00; slv_rx = 8'h00;
        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);

        spi_xfer(8'hA5, 8'h3C);
        spi_xfer(8'hFF, 8'h00);
        spi_xfer(8'h81, 8'h7E);

        sck_period = t_rise2 - t_rise1;
        $display("[%0t] measured SCK period = %.2f ns (expected %.2f ns)",
                 $time, sck_period, 2.0*CLK_DIV*CLK_PERIOD_NS);
        if (sck_period < 0.9*2.0*CLK_DIV*CLK_PERIOD_NS ||
            sck_period > 1.1*2.0*CLK_DIV*CLK_PERIOD_NS) begin
            errors = errors + 1;
            $display("[%0t]   FAIL: SCK frequency out of tolerance", $time);
        end

        $display("");
        $display("==================== tb_spi_master ====================");
        if (errors == 0) $display("  STATUS: PASS  (all transfers correct)");
        else             $display("  STATUS: FAIL  (%0d error(s))", errors);
        $display("=======================================================");
        $finish;
    end

    initial begin
        #200_000;
        $display("[%0t] TIMEOUT — test did not finish", $time);
        $finish;
    end

endmodule
