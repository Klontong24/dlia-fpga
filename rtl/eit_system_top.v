// eit_system_top.v - Top level: dual-channel digital lock-in (ADC -> mixer -> accumulator -> 2x CORDIC -> delta phase).
module eit_system_top (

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

    output wire              cdc_overflow_err,

    output wire              cordic_valid,
    output wire       [31:0] cordic_mag_body,
    output wire signed [31:0] cordic_phase_body,
    output wire       [31:0] cordic_mag_ref,
    output wire signed [31:0] cordic_phase_ref,
    output wire signed [31:0] delta_phase,

    output wire              W5500_SCK,
    output wire              W5500_MOSI,
    input  wire              W5500_MISO,
    output wire              W5500_CS_n,
    output wire              W5500_RST_n,

    output wire              w5500_init_done,
    output wire              w5500_init_error,
    output wire        [7:0] w5500_versionr,
    output wire        [7:0] w5500_sn_sr,
    output wire        [4:0] w5500_init_step,
    output wire              w5500_fifo_overflow,
    output wire              w5500_streamer_busy,
    output wire       [31:0] w5500_samples_sent,
    output wire       [15:0] w5500_batches_sent,
    output wire       [15:0] w5500_last_tx_fsr,
    output wire       [15:0] w5500_last_tx_wr
);

    wire clk_p_0deg, clk_n_180deg, pll_stable;
    wire rst_n_ada, rst_n_adb;

    wire signed [13:0] DATA_A, DATA_B;

    wire signed [29:0] mixer_I_A,   mixer_Q_A;
    wire signed [29:0] mixer_I_ref, mixer_Q_ref;
    wire               mixer_valid;

    wire signed [31:0] result_I_A,   result_Q_A;
    wire signed [31:0] result_I_ref, result_Q_ref;
    wire               accum_new_data;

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
    assign AD_sclk   = 1'b1;

    reset_sync #(.STAGES(2)) u_rst_ada (
        .clk         (ADA_DCO),
        .async_rst_n (pll_stable),
        .sync_rst_n  (rst_n_ada)
    );

    reset_sync #(.STAGES(2)) u_rst_adb (
        .clk         (ADB_DCO),
        .async_rst_n (pll_stable),
        .sync_rst_n  (rst_n_adb)
    );

	 wire align_locked_int;
    wire mixer_valid_gated;

    adc_capture_align #(
		  .FIFO_DEPTH   (16),
        .TARGET_FILL  (8),
        .SETTLE_CYC   (32),
        .MAX_PIPE     (32),
        .CH_A_LATENCY (12)
    ) u_adc_align (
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
        .align_locked     (align_locked_int)
    );

    nco_mixer_pipe #(
        .PHASE_INC (32'd2863312)
    ) u_nco_mixer (
        .clk         (ADA_DCO),
        .rst_n       (rst_n_ada),
        .DATA_A      (DATA_A),
        .DATA_B      (DATA_B),
        .mixer_I_A   (mixer_I_A),
        .mixer_Q_A   (mixer_Q_A),
        .mixer_I_ref (mixer_I_ref),
        .mixer_Q_ref (mixer_Q_ref),
        .valid_out   (mixer_valid)
    );

	 assign mixer_valid_gated = mixer_valid & align_locked_int;

    lock_in_accum #(
        .ACCUM_LEN   (1500),
        .ACCUM_SHIFT (11)
    ) u_accum (
        .clk          (ADA_DCO),
        .rst_n        (rst_n_ada),
        .mixer_I_A    (mixer_I_A),
        .mixer_Q_A    (mixer_Q_A),
        .mixer_I_ref  (mixer_I_ref),
        .mixer_Q_ref  (mixer_Q_ref),
        .result_I_A   (result_I_A),
        .result_Q_A   (result_Q_A),
        .result_I_ref (result_I_ref),
        .result_Q_ref (result_Q_ref),
		  .valid_in 	 (mixer_valid_gated),
        .new_data     (accum_new_data)
    );

    cordic_iq #(.STAGES(16), .WIDTH(32)) u_cordic_body (
        .clk       (ADA_DCO),
        .rst_n     (rst_n_ada),
        .valid_in  (accum_new_data),
        .i_in      (result_I_A),
        .q_in      (result_Q_A),
        .valid_out (cordic_valid),
        .magnitude (cordic_mag_body),
        .phase     (cordic_phase_body)
    );

    cordic_iq #(.STAGES(16), .WIDTH(32)) u_cordic_ref (
        .clk       (ADA_DCO),
        .rst_n     (rst_n_ada),
        .valid_in  (accum_new_data),
        .i_in      (result_I_ref),
        .q_in      (result_Q_ref),
        .valid_out (),
        .magnitude (cordic_mag_ref),
        .phase     (cordic_phase_ref)
    );

    assign delta_phase = cordic_phase_body - cordic_phase_ref;

    wire rst_n_50;
    reset_sync #(.STAGES(2)) u_rst_50 (
        .clk         (clk_50mhz),
        .async_rst_n (pll_stable),
        .sync_rst_n  (rst_n_50)
    );

    w5500_data_link #(
        .INIT_CLK_HZ        (50_000_000),
        .SPI_DIV_INIT       (4),
        .SPI_DIV_STREAM     (1),
        .MAC_ADDR           (48'h02_00_00_00_00_01),
        .SRC_IP             (32'hC0_A8_01_64),
        .SUBNET_MASK        (32'hFF_FF_FF_00),
        .GATEWAY_IP         (32'hC0_A8_01_01),
        .DST_IP             (32'hC0_A8_01_0A),
        .SRC_PORT           (16'd5000),
        .DST_PORT           (16'd5000),
        .CONNECT_TIMEOUT_MS (30000),

        .BATCH_SAMPLES      (64),
        .FIFO_DEPTH         (256),
        .BACKOFF_CYC        (50_000)
    ) u_w5500 (
        .clk          (clk_50mhz),
        .rst_n        (rst_n_50),
        .prod_clk     (ADA_DCO),
        .prod_rst_n   (rst_n_ada),
        .cordic_valid (cordic_valid),
        .cordic_mag_body    (cordic_mag_body),
        .cordic_phase_body  (cordic_phase_body),
        .cordic_mag_ref     (cordic_mag_ref),
        .cordic_phase_ref   (cordic_phase_ref),
        .cordic_delta_phase (delta_phase),
        .w5500_sck     (W5500_SCK),
        .w5500_mosi    (W5500_MOSI),
        .w5500_miso    (W5500_MISO),
        .w5500_cs_n    (W5500_CS_n),
        .w5500_rst_n_o (W5500_RST_n),
        .init_done     (w5500_init_done),
        .init_error    (w5500_init_error),
        .versionr      (w5500_versionr),
        .sn_sr_last    (w5500_sn_sr),
        .init_step     (w5500_init_step),
        .fifo_overflow (w5500_fifo_overflow),
        .streamer_busy (w5500_streamer_busy),
        .samples_sent  (w5500_samples_sent),
        .batches_sent  (w5500_batches_sent),
        .last_tx_fsr   (w5500_last_tx_fsr),
        .last_tx_wr    (w5500_last_tx_wr)
    );

endmodule
