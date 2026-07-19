// top_adc_wrapper_standalone.v - Standalone ADC-capture top level (alternate build target).
module top_adc_wrapper_standalone (

    input  wire        clk_50mhz,
    output wire        AD_sclk,

    input  wire        ADA_DCO,
    input  wire [13:0] ADA_D,
    output wire        ADA_CLK_P,
    output wire        ADA_CLK_N,

    input  wire        ADB_DCO,
    input  wire [13:0] ADB_D,
    output wire        ADB_CLK_P,
    output wire        ADB_CLK_N,

    output wire        cordic_body_valid,
    output wire [31:0] cordic_mag_body,
    output wire signed [31:0] cordic_phase_body,

    output wire        cordic_ref_valid,
    output wire [31:0] cordic_mag_ref,
    output wire signed [31:0] cordic_phase_ref,

    output wire signed [31:0] delta_phase_w,

    output wire        cdc_overflow_err
);

wire clk_p_0deg, clk_n_180deg, pll_stable;

gclk pll_1 (
    .refclk   (clk_50mhz),
    .rst      (1'b0),
    .outclk_0 (clk_p_0deg),
    .outclk_1 (clk_n_180deg),
    .locked   (pll_stable)
);

assign ADA_CLK_P = clk_p_0deg;
assign ADA_CLK_N = clk_n_180deg;
assign ADB_CLK_P = clk_p_0deg;
assign ADB_CLK_N = clk_n_180deg;

assign AD_sclk = 1'b1;

reg pll_stable_dco1, pll_stable_dco2;

always @(posedge ADA_DCO or negedge pll_stable) begin
    if (!pll_stable) begin
        pll_stable_dco1 <= 1'b0;
        pll_stable_dco2 <= 1'b0;
    end else begin
        pll_stable_dco1 <= 1'b1;
        pll_stable_dco2 <= pll_stable_dco1;
    end
end

reg pll_stable_adb1, pll_stable_adb2;

always @(posedge ADB_DCO or negedge pll_stable) begin
    if (!pll_stable) begin
        pll_stable_adb1 <= 1'b0;
        pll_stable_adb2 <= 1'b0;
    end else begin
        pll_stable_adb1 <= 1'b1;
        pll_stable_adb2 <= pll_stable_adb1;
    end
end

reg signed [13:0] DATA_A_raw;

always @(posedge ADA_DCO) begin
    DATA_A_raw <= ADA_D;
end

reg signed [13:0] DATA_B_adb;

always @(posedge ADB_DCO) begin
    if (!pll_stable_adb2)
        DATA_B_adb <= 14'sd0;
    else
        DATA_B_adb <= ADB_D;
end

wire signed [13:0] DATA_B_raw;
wire               fifo_empty;
wire               fifo_full;

dcfifo #(
    .lpm_width          (14),
    .lpm_numwords       (4),
    .lpm_widthu         (2),
    .lpm_showahead      ("ON"),
    .overflow_checking  ("ON"),
    .underflow_checking ("ON"),
    .use_eab            ("OFF"),
    .add_usedw_msb_bit  ("OFF"),
    .rdsync_delaypipe   (3),
    .wrsync_delaypipe   (3)
) cdc_fifo_b (
    .aclr    (!pll_stable),
    .wrclk   (ADB_DCO),
    .wrreq   (pll_stable_adb2),
    .data    (DATA_B_adb),
    .rdclk   (ADA_DCO),
    .rdreq   (!fifo_empty),
    .q       (DATA_B_raw),
    .rdempty (fifo_empty),
    .wrfull  (fifo_full),
    .wrempty (),
    .rdfull  (),
    .rdusedw (),
    .wrusedw ()
);

assign cdc_overflow_err = fifo_full & pll_stable_adb2;

reg signed [13:0] DATA_A;
reg signed [13:0] DATA_B;
reg signed [13:0] DATA_B_hold;

always @(posedge ADA_DCO) begin
    if (!pll_stable_dco2) begin
        DATA_A      <= 14'sd0;
        DATA_B      <= 14'sd0;
        DATA_B_hold <= 14'sd0;
    end else begin
        DATA_A <= DATA_A_raw;
        if (!fifo_empty) begin
            DATA_B      <= DATA_B_raw;
            DATA_B_hold <= DATA_B_raw;
        end else begin
            DATA_B <= DATA_B_hold;
        end
    end
end

localparam [31:0] PHASE_INC = 32'd2863312;

wire signed [15:0] nco_sin, nco_cos;
wire               nco_valid;

my_nco inst_nco (
    .clk       (ADA_DCO),
    .reset_n   (pll_stable_dco2),
    .clken     (1'b1),
    .phi_inc_i (PHASE_INC),
    .fsin_o    (nco_sin),
    .fcos_o    (nco_cos),
    .out_valid (nco_valid)
);

reg signed [29:0] mixer_I_A,   mixer_Q_A;
reg signed [29:0] mixer_I_ref, mixer_Q_ref;

always @(posedge ADA_DCO) begin
    if (nco_valid) begin
        mixer_I_A   <= DATA_A * nco_cos;
        mixer_Q_A   <= DATA_A * nco_sin;
        mixer_I_ref <= DATA_B * nco_cos;
        mixer_Q_ref <= DATA_B * nco_sin;
    end
end

reg signed [29:0] mixer_I_A_d,   mixer_Q_A_d;
reg signed [29:0] mixer_I_ref_d, mixer_Q_ref_d;
reg               nco_valid_d;

always @(posedge ADA_DCO) begin
    if (!pll_stable_dco2) begin
        mixer_I_A_d   <= 30'sd0;
        mixer_Q_A_d   <= 30'sd0;
        mixer_I_ref_d <= 30'sd0;
        mixer_Q_ref_d <= 30'sd0;
        nco_valid_d   <= 1'b0;
    end else begin
        mixer_I_A_d   <= mixer_I_A;
        mixer_Q_A_d   <= mixer_Q_A;
        mixer_I_ref_d <= mixer_I_ref;
        mixer_Q_ref_d <= mixer_Q_ref;
        nco_valid_d   <= nco_valid;
    end
end

localparam integer ACCUM_LEN   = 4500;
localparam integer ACCUM_SHIFT = 12;

reg signed [51:0] accum_I_A,   accum_Q_A;
reg signed [51:0] accum_I_ref, accum_Q_ref;
reg        [15:0] cnt;

reg signed [31:0] result_I_A_r,   result_Q_A_r;
reg signed [31:0] result_I_ref_r, result_Q_ref_r;
reg               new_data_dco;

always @(posedge ADA_DCO) begin
    if (!pll_stable_dco2) begin
        accum_I_A      <= 52'sd0;
        accum_Q_A      <= 52'sd0;
        accum_I_ref    <= 52'sd0;
        accum_Q_ref    <= 52'sd0;
        cnt            <= 16'd0;
        result_I_A_r   <= 32'sd0;
        result_Q_A_r   <= 32'sd0;
        result_I_ref_r <= 32'sd0;
        result_Q_ref_r <= 32'sd0;
        new_data_dco   <= 1'b0;
    end else if (nco_valid_d) begin
        new_data_dco <= 1'b0;

        if (cnt == ACCUM_LEN - 1) begin

            result_I_A_r   <= (accum_I_A   + mixer_I_A_d   + 52'sd2048) >>> ACCUM_SHIFT;
            result_Q_A_r   <= (accum_Q_A   + mixer_Q_A_d   + 52'sd2048) >>> ACCUM_SHIFT;
            result_I_ref_r <= (accum_I_ref + mixer_I_ref_d + 52'sd2048) >>> ACCUM_SHIFT;
            result_Q_ref_r <= (accum_Q_ref + mixer_Q_ref_d + 52'sd2048) >>> ACCUM_SHIFT;

            accum_I_A    <= 52'sd0;
            accum_Q_A    <= 52'sd0;
            accum_I_ref  <= 52'sd0;
            accum_Q_ref  <= 52'sd0;
            cnt          <= 16'd0;
            new_data_dco <= 1'b1;
        end else begin
            accum_I_A   <= accum_I_A   + mixer_I_A_d;
            accum_Q_A   <= accum_Q_A   + mixer_Q_A_d;
            accum_I_ref <= accum_I_ref + mixer_I_ref_d;
            accum_Q_ref <= accum_Q_ref + mixer_Q_ref_d;
            cnt         <= cnt + 1'b1;
        end
    end else begin
        new_data_dco <= 1'b0;
    end
end

cordic_iq #(
    .STAGES (16),
    .WIDTH  (32)
) u_cordic_body (
    .clk       (ADA_DCO),
    .rst_n     (pll_stable_dco2),
    .valid_in  (new_data_dco),
    .i_in      (result_I_A_r),
    .q_in      (result_Q_A_r),
    .valid_out (cordic_body_valid),
    .magnitude (cordic_mag_body),
    .phase     (cordic_phase_body)
);

cordic_iq #(
    .STAGES (16),
    .WIDTH  (32)
) u_cordic_ref (
    .clk       (ADA_DCO),
    .rst_n     (pll_stable_dco2),
    .valid_in  (new_data_dco),
    .i_in      (result_I_ref_r),
    .q_in      (result_Q_ref_r),
    .valid_out (cordic_ref_valid),
    .magnitude (cordic_mag_ref),
    .phase     (cordic_phase_ref)
);

reg signed [31:0] delta_phase_r;

always @(posedge ADA_DCO) begin
    if (!pll_stable_dco2) begin
        delta_phase_r <= 32'sd0;
    end else if (cordic_body_valid && cordic_ref_valid) begin
        delta_phase_r <= cordic_phase_body - cordic_phase_ref;
    end
end

assign delta_phase_w = delta_phase_r;

endmodule
