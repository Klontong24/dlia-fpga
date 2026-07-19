// tb_adc_align_counter.v - Testbench for adc_capture_align.
`timescale 1ns/1ps

module tb_adc_align_counter;

    localparam real    PERIOD_NS = 6.666;
    localparam integer SIM_NS    = 80_000;
    localparam integer LAT_MIN   = 9;
    localparam integer LAT_MAX   = 16;
    localparam integer NUM_SCEN  = 4;

    reg               ADA_DCO    = 1'b0;
    reg               pll_stable = 1'b0;
    reg               rst_n_ada  = 1'b0;
    reg signed [13:0] ADA_D      = 14'sd0;

    always #(PERIOD_NS/2.0) ADA_DCO = ~ADA_DCO;

    initial begin
        #100; pll_stable = 1'b1;
        #50;  rst_n_ada  = 1'b1;
    end

    always @(posedge ADA_DCO or negedge rst_n_ada) begin
        if (!rst_n_ada) ADA_D <= 14'sd0;
        else            ADA_D <= ADA_D + 14'sd1;
    end

    genvar s, l;
    generate
        for (s = 0; s < NUM_SCEN; s = s + 1) begin : scen

            localparam real PHASE_NS =
                (s == 0) ? 0.0 :
                (s == 1) ? 1.2 :
                (s == 2) ? 2.5 :
                           5.0 ;

            reg               ADB_DCO    = 1'b0;
            reg               rst_n_adb  = 1'b0;
            reg signed [13:0] ADB_D      = 14'sd0;

            initial begin
                if (PHASE_NS > 0.0) #(PHASE_NS);
                forever #(PERIOD_NS/2.0) ADB_DCO = ~ADB_DCO;
            end

            initial begin
                #150; rst_n_adb = 1'b1;
            end

            always @(posedge ADB_DCO or negedge rst_n_adb) begin
                if (!rst_n_adb) ADB_D <= 14'sd0;
                else            ADB_D <= ADB_D + 14'sd1;
            end

            for (l = LAT_MIN; l <= LAT_MAX; l = l + 1) begin : lat
                wire signed [13:0] DATA_A;
                wire signed [13:0] DATA_B;
                wire               cdc_overflow_err;
                wire               align_locked;

                adc_capture_align #(
                    .FIFO_DEPTH   (16),
                    .TARGET_FILL  (8),
                    .SETTLE_CYC   (32),
                    .MAX_PIPE     (32),
                    .CH_A_LATENCY (l)
                ) dut (
                    .ADA_DCO          (ADA_DCO),
                    .ADB_DCO          (ADB_DCO),
                    .pll_stable       (pll_stable),
                    .rst_n_ada        (rst_n_ada),
                    .rst_n_adb        (rst_n_adb),
                    .ADA_D            (ADA_D),
                    .ADB_D            (ADB_D),
                    .DATA_A           (DATA_A),
                    .DATA_B           (DATA_B),
                    .cdc_overflow_err (cdc_overflow_err),
                    .align_locked     (align_locked)
                );

                integer chk = 0;
                integer err = 0;
                always @(posedge ADA_DCO) begin
                    if (align_locked) begin
                        chk = chk + 1;
                        if (DATA_A !== DATA_B)
                            err = err + 1;
                    end
                end
            end
        end
    endgenerate

    integer best_lat_0, best_lat_1, best_lat_2, best_lat_3;

    initial begin
        #(SIM_NS);
        $display("");
        $display("================================================================");
        $display("  MULTI-PHASE ALIGNMENT MATRIX     (sim time = %0d ns)", SIM_NS);
        $display("================================================================");
        $display("");
        $display("  Scenario | Phase   | CH_A_LAT | err/chk        | status");
        $display("  ---------+---------+----------+----------------+--------");

        report_row(0, 0.0,  9, scen[0].lat[9].err,  scen[0].lat[9].chk);
        report_row(0, 0.0, 10, scen[0].lat[10].err, scen[0].lat[10].chk);
        report_row(0, 0.0, 11, scen[0].lat[11].err, scen[0].lat[11].chk);
        report_row(0, 0.0, 12, scen[0].lat[12].err, scen[0].lat[12].chk);
        report_row(0, 0.0, 13, scen[0].lat[13].err, scen[0].lat[13].chk);
        report_row(0, 0.0, 14, scen[0].lat[14].err, scen[0].lat[14].chk);
        report_row(0, 0.0, 15, scen[0].lat[15].err, scen[0].lat[15].chk);
        report_row(0, 0.0, 16, scen[0].lat[16].err, scen[0].lat[16].chk);
        $display("  ---------+---------+----------+----------------+--------");

        report_row(1, 1.2,  9, scen[1].lat[9].err,  scen[1].lat[9].chk);
        report_row(1, 1.2, 10, scen[1].lat[10].err, scen[1].lat[10].chk);
        report_row(1, 1.2, 11, scen[1].lat[11].err, scen[1].lat[11].chk);
        report_row(1, 1.2, 12, scen[1].lat[12].err, scen[1].lat[12].chk);
        report_row(1, 1.2, 13, scen[1].lat[13].err, scen[1].lat[13].chk);
        report_row(1, 1.2, 14, scen[1].lat[14].err, scen[1].lat[14].chk);
        report_row(1, 1.2, 15, scen[1].lat[15].err, scen[1].lat[15].chk);
        report_row(1, 1.2, 16, scen[1].lat[16].err, scen[1].lat[16].chk);
        $display("  ---------+---------+----------+----------------+--------");

        report_row(2, 2.5,  9, scen[2].lat[9].err,  scen[2].lat[9].chk);
        report_row(2, 2.5, 10, scen[2].lat[10].err, scen[2].lat[10].chk);
        report_row(2, 2.5, 11, scen[2].lat[11].err, scen[2].lat[11].chk);
        report_row(2, 2.5, 12, scen[2].lat[12].err, scen[2].lat[12].chk);
        report_row(2, 2.5, 13, scen[2].lat[13].err, scen[2].lat[13].chk);
        report_row(2, 2.5, 14, scen[2].lat[14].err, scen[2].lat[14].chk);
        report_row(2, 2.5, 15, scen[2].lat[15].err, scen[2].lat[15].chk);
        report_row(2, 2.5, 16, scen[2].lat[16].err, scen[2].lat[16].chk);
        $display("  ---------+---------+----------+----------------+--------");

        report_row(3, 5.0,  9, scen[3].lat[9].err,  scen[3].lat[9].chk);
        report_row(3, 5.0, 10, scen[3].lat[10].err, scen[3].lat[10].chk);
        report_row(3, 5.0, 11, scen[3].lat[11].err, scen[3].lat[11].chk);
        report_row(3, 5.0, 12, scen[3].lat[12].err, scen[3].lat[12].chk);
        report_row(3, 5.0, 13, scen[3].lat[13].err, scen[3].lat[13].chk);
        report_row(3, 5.0, 14, scen[3].lat[14].err, scen[3].lat[14].chk);
        report_row(3, 5.0, 15, scen[3].lat[15].err, scen[3].lat[15].chk);
        report_row(3, 5.0, 16, scen[3].lat[16].err, scen[3].lat[16].chk);
        $display("");

        $display("================================================================");
        $display("  INTERPRETATION");
        $display("================================================================");
        $display("  - For EACH scenario, exactly ONE CH_A_LATENCY should give");
        $display("    err=0 (PASS). That is the optimal value for that phase.");
        $display("  - Skew shifts +/-1 cycle per +/-0.5 unit of phase offset (typical).");
        $display("  - For deployment: pick the CH_A_LATENCY covering your board's");
        $display("    expected phase range (confirm with a hardware loopback test).");
        $display("");

        $stop;
    end

    task report_row;
        input integer scen_idx;
        input real    phase_ns;
        input integer ch_a_lat;
        input integer err_n;
        input integer chk_n;
        begin
            $display("    %0d     | %.2f ns |   %2d     | %5d / %5d  | %s",
                scen_idx, phase_ns, ch_a_lat, err_n, chk_n,
                (err_n == 0 && chk_n > 0) ? "PASS" : "FAIL");
        end
    endtask

endmodule
