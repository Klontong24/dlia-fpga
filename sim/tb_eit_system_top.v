// tb_eit_system_top.v - Testbench for eit_system_top.
`timescale 1ns/1ps

module tb_eit_system_top;

    localparam real ADC_PERIOD_NS   = 6.6667;
    localparam real CLK50_PERIOD_NS = 20.0;

    localparam integer CARRIER_DIV = 1500;
    localparam integer AMP         = 8000;
    real PI = 3.14159265358979;

    localparam integer MAG_THRESH   = 1_000_000;
    localparam integer MAG_ZERO_MAX = 1000;

    localparam integer DELTA_MAX    = 21_474_836;

    reg clk_50  = 1'b0;
    reg ada_dco = 1'b0;
    reg adb_dco = 1'b0;

    always #(CLK50_PERIOD_NS/2.0) clk_50  = ~clk_50;
    always #(ADC_PERIOD_NS/2.0)   ada_dco = ~ada_dco;
    always #(ADC_PERIOD_NS/2.0)   adb_dco = ~adb_dco;

    reg signed [13:0] ada_d = 14'sd0;
    reg signed [13:0] adb_d = 14'sd0;
    reg               zero_in = 1'b0;
    integer           k = 0;

    function signed [13:0] tone(input integer idx);
        real ang;
        integer s;
    begin
        ang  = 2.0 * PI * (idx % CARRIER_DIV) / (1.0*CARRIER_DIV);
        s    = $rtoi(AMP * $cos(ang));
        tone = s[13:0];
    end
    endfunction

    always @(posedge ada_dco) begin
        k <= k + 1;
        if (zero_in) begin
            ada_d <= 14'sd0;
            adb_d <= 14'sd0;
        end else begin
            ada_d <= tone(k);
            adb_d <= tone(k);
        end
    end

    wire        AD_sclk, ADA_CLK_P, ADA_CLK_N, ADB_CLK_P, ADB_CLK_N;
    wire        cdc_overflow_err;
    wire        cordic_valid;
    wire [31:0] cordic_mag_body;
    wire signed [31:0] cordic_phase_body;
    wire [31:0] cordic_mag_ref;
    wire signed [31:0] cordic_phase_ref;
    wire signed [31:0] delta_phase;

    wire        W5500_SCK, W5500_MOSI, W5500_CS_n, W5500_RST_n;
    wire        w5500_init_done, w5500_init_error;
    wire [7:0]  w5500_versionr, w5500_sn_sr;
    wire [4:0]  w5500_init_step;
    wire        w5500_fifo_overflow, w5500_streamer_busy;
    wire [31:0] w5500_samples_sent;
    wire [15:0] w5500_batches_sent, w5500_last_tx_fsr, w5500_last_tx_wr;

    eit_system_top dut (
        .clk_50mhz          (clk_50),
        .AD_sclk            (AD_sclk),
        .ADA_DCO            (ada_dco),
        .ADA_D              (ada_d),
        .ADA_CLK_P          (ADA_CLK_P),
        .ADA_CLK_N          (ADA_CLK_N),
        .ADB_DCO            (adb_dco),
        .ADB_D              (adb_d),
        .ADB_CLK_P          (ADB_CLK_P),
        .ADB_CLK_N          (ADB_CLK_N),
        .cdc_overflow_err   (cdc_overflow_err),
        .cordic_valid       (cordic_valid),
        .cordic_mag_body    (cordic_mag_body),
        .cordic_phase_body  (cordic_phase_body),
        .cordic_mag_ref     (cordic_mag_ref),
        .cordic_phase_ref   (cordic_phase_ref),
        .delta_phase        (delta_phase),
        .W5500_SCK          (W5500_SCK),
        .W5500_MOSI         (W5500_MOSI),
        .W5500_MISO         (1'b0),
        .W5500_CS_n         (W5500_CS_n),
        .W5500_RST_n        (W5500_RST_n),
        .w5500_init_done    (w5500_init_done),
        .w5500_init_error   (w5500_init_error),
        .w5500_versionr     (w5500_versionr),
        .w5500_sn_sr        (w5500_sn_sr),
        .w5500_init_step    (w5500_init_step),
        .w5500_fifo_overflow(w5500_fifo_overflow),
        .w5500_streamer_busy(w5500_streamer_busy),
        .w5500_samples_sent (w5500_samples_sent),
        .w5500_batches_sent (w5500_batches_sent),
        .w5500_last_tx_fsr  (w5500_last_tx_fsr),
        .w5500_last_tx_wr   (w5500_last_tx_wr)
    );

    reg [31:0]        last_mag_body = 32'd0;
    reg [31:0]        last_mag_ref  = 32'd0;
    reg signed [31:0] last_delta    = 32'sd0;
    integer           nvalid        = 0;

    always @(posedge ada_dco) begin
        if (cordic_valid) begin
            last_mag_body <= cordic_mag_body;
            last_mag_ref  <= cordic_mag_ref;
            last_delta    <= delta_phase;
            nvalid        <= nvalid + 1;
            $display("[%0t] window %0d: mag_body=%0d mag_ref=%0d delta_phase=%0d",
                     $time, nvalid + 1, cordic_mag_body, cordic_mag_ref,
                     $signed(delta_phase));
        end
    end

    integer errors = 0;

    function integer iabs(input signed [31:0] v);
        begin iabs = (v < 0) ? -v : v; end
    endfunction

    task wait_windows(input integer n);
        integer target;
    begin
        target = nvalid + n;
        while (nvalid < target) @(posedge ada_dco);
    end
    endtask

    initial begin
        zero_in = 1'b0;

        wait_windows(3);
        @(posedge ada_dco); #1;

        $display("");
        $display("--- Phase 1 check (tone present, A==B) ---");
        if (last_mag_body < MAG_THRESH) begin
            errors = errors + 1;
            $display("  FAIL: mag_body=%0d below threshold %0d", last_mag_body, MAG_THRESH);
        end else $display("  ok  : mag_body=%0d (>= %0d)", last_mag_body, MAG_THRESH);

        if (last_mag_ref < MAG_THRESH) begin
            errors = errors + 1;
            $display("  FAIL: mag_ref=%0d below threshold %0d", last_mag_ref, MAG_THRESH);
        end else $display("  ok  : mag_ref=%0d (>= %0d)", last_mag_ref, MAG_THRESH);

        if (iabs(last_delta) > DELTA_MAX) begin
            errors = errors + 1;
            $display("  FAIL: |delta_phase|=%0d > %0d (channels not aligned?)",
                     iabs(last_delta), DELTA_MAX);
        end else $display("  ok  : |delta_phase|=%0d (~0, channels aligned)", iabs(last_delta));

        if (cdc_overflow_err !== 1'b0) begin
            errors = errors + 1;
            $display("  FAIL: cdc_overflow_err asserted");
        end else $display("  ok  : cdc_overflow_err = 0");

        zero_in = 1'b1;
        wait_windows(3);
        @(posedge ada_dco); #1;

        $display("");
        $display("--- Phase 2 check (zero input) ---");
        if (last_mag_body > MAG_ZERO_MAX) begin
            errors = errors + 1;
            $display("  FAIL: mag_body=%0d not ~0 with zero input", last_mag_body);
        end else $display("  ok  : mag_body=%0d (~0)", last_mag_body);

        if (last_mag_ref > MAG_ZERO_MAX) begin
            errors = errors + 1;
            $display("  FAIL: mag_ref=%0d not ~0 with zero input", last_mag_ref);
        end else $display("  ok  : mag_ref=%0d (~0)", last_mag_ref);

        $display("");
        $display("================= tb_eit_system_top =================");
        $display("  windows observed     = %0d", nvalid);
        if (errors == 0) $display("  STATUS: PASS  (DSP chain functional)");
        else             $display("  STATUS: FAIL  (%0d error(s))", errors);
        $display("=====================================================");
        $finish;
    end

    initial begin
        #2_000_000;
        $display("[%0t] TIMEOUT — only %0d CORDIC windows seen. "
               , $time, nvalid);
        $display("         Check that align_locked asserts and valid flows.");
        $finish;
    end

endmodule

module gclk (
    input  wire refclk,
    input  wire rst,
    output wire outclk_0,
    output wire outclk_1,
    output reg  locked
);
    assign outclk_0 = refclk;
    assign outclk_1 = ~refclk;

    initial begin
        locked = 1'b0;
        #200;
        locked = 1'b1;
    end

    always @(posedge rst) locked <= 1'b0;
endmodule
