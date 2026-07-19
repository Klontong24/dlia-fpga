// tb_w5500_bringup.v - Testbench for w5500_bringup.
`timescale 1ns/1ps

module tb_w5500_bringup;

    localparam integer CLK_HZ = 50_000_000;
    localparam real    CLK_PERIOD_NS = 1_000_000_000.0 / CLK_HZ;

    reg clk = 1'b0;
    reg rst_n = 1'b0;

    always #(CLK_PERIOD_NS/2.0) clk = ~clk;

    initial begin
        #100; rst_n = 1'b1;
    end

    wire       w5500_sck, w5500_mosi, w5500_cs_n, w5500_rst_n;
    reg        w5500_miso;
    wire       led_ok, led_fail;
    wire [7:0] last_versionr;
    wire [15:0] success_count, fail_count;

    w5500_bringup #(
        .CLK_HZ  (100_000),
        .SPI_DIV (2)
    ) dut (
        .clk            (clk),
        .rst_n          (rst_n),
        .w5500_sck      (w5500_sck),
        .w5500_mosi     (w5500_mosi),
        .w5500_miso     (w5500_miso),
        .w5500_cs_n     (w5500_cs_n),
        .w5500_rst_n    (w5500_rst_n),
        .led_ok         (led_ok),
        .led_fail       (led_fail),
        .last_versionr  (last_versionr),
        .success_count  (success_count),
        .fail_count     (fail_count)
    );

    reg [7:0]  bfm_rx_byte;
    reg [2:0]  bfm_bit_idx;
    reg [3:0]  bfm_byte_idx;
    reg [7:0]  bfm_tx_byte;
    reg [7:0]  bfm_history [0:15];

    always @(negedge w5500_cs_n) begin
        bfm_rx_byte  = 8'h00;
        bfm_bit_idx  = 0;
        bfm_byte_idx = 0;
        bfm_tx_byte  = 8'hAB;
    end

    always @(posedge w5500_sck) begin
        if (!w5500_cs_n) begin
            bfm_rx_byte[7 - bfm_bit_idx] = w5500_mosi;
            if (bfm_bit_idx == 7) begin

                bfm_history[bfm_byte_idx] = bfm_rx_byte;
                $display("[%0t] BFM RX byte %0d: 0x%02h",
                    $time, bfm_byte_idx, bfm_rx_byte);

                if (bfm_byte_idx == 2) begin
                    if (bfm_history[0] == 8'h00 &&
                        bfm_history[1] == 8'h39 &&
                        bfm_history[2] == 8'h00) begin
                        bfm_tx_byte = 8'h04;
                        $display("[%0t] BFM: VERSIONR read detected, responding 0x04",
                            $time);
                    end else begin
                        bfm_tx_byte = 8'hAB;
                        $display("[%0t] BFM: Unknown transaction, responding 0xAB",
                            $time);
                    end
                end

                bfm_byte_idx = bfm_byte_idx + 1;
                bfm_bit_idx  = 0;
            end else begin
                bfm_bit_idx = bfm_bit_idx + 1;
            end
        end
    end

    initial w5500_miso = 1'b0;
    always @(negedge w5500_sck) begin
        if (!w5500_cs_n) begin

            w5500_miso <= bfm_tx_byte[7 - bfm_bit_idx];
        end
    end

    always @(negedge w5500_cs_n) begin
        w5500_miso <= bfm_tx_byte[7];
    end

    initial begin

        #2_000_000;

        $display("");
        $display("============================================");
        $display("  TEST RESULTS");
        $display("============================================");
        $display("  success_count = %0d", success_count);
        $display("  fail_count    = %0d", fail_count);
        $display("  last_versionr = 0x%02h (expected 0x04)", last_versionr);
        $display("  led_ok        = %b", led_ok);
        $display("  led_fail      = %b", led_fail);
        $display("============================================");

        if (success_count > 0 && fail_count == 0 && last_versionr == 8'h04)
            $display("  STATUS: PASS ✓");
        else
            $display("  STATUS: FAIL ✗");
        $display("");

        $stop;
    end

endmodule
