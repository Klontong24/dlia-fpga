// w5500_data_link.v - Wrapper tying together the W5500 init FSM and the result streamer.
module w5500_data_link #(

    parameter integer SPI_DIV_INIT      = 4,
    parameter [47:0]  MAC_ADDR          = 48'h02_00_00_00_00_01,
    parameter [31:0]  SRC_IP            = 32'hC0_A8_01_64,
    parameter [31:0]  SUBNET_MASK       = 32'hFF_FF_FF_00,
    parameter [31:0]  GATEWAY_IP        = 32'hC0_A8_01_01,
    parameter [31:0]  DST_IP            = 32'hC0_A8_01_0A,
    parameter [15:0]  SRC_PORT          = 16'd5000,
    parameter [15:0]  DST_PORT          = 16'd5000,
    parameter integer CONNECT_TIMEOUT_MS = 5000,
    parameter integer INIT_CLK_HZ        = 50_000_000,

    parameter integer SPI_DIV_STREAM   = 1,
    parameter integer BATCH_SAMPLES    = 64,
    parameter integer FIFO_DEPTH       = 256,
    parameter integer BACKOFF_CYC      = 50_000
)(
    input  wire        clk,
    input  wire        rst_n,
    input  wire        prod_clk,
    input  wire        prod_rst_n,

    input  wire                cordic_valid,
    input  wire        [31:0]  cordic_mag_body,
    input  wire signed [31:0]  cordic_phase_body,
    input  wire        [31:0]  cordic_mag_ref,
    input  wire signed [31:0]  cordic_phase_ref,
    input  wire signed [31:0]  cordic_delta_phase,

    output wire        w5500_sck,
    output wire        w5500_mosi,
    input  wire        w5500_miso,
    output wire        w5500_cs_n,
    output wire        w5500_rst_n_o,

    output wire        init_done,
    output wire        init_error,
    output wire [7:0]  versionr,
    output wire [7:0]  sn_sr_last,
    output wire [4:0]  init_step,

    output wire        fifo_overflow,
    output wire        streamer_busy,
    output wire [31:0] samples_sent,
    output wire [15:0] batches_sent,
    output wire [15:0] last_tx_fsr,
    output wire [15:0] last_tx_wr
);

    wire init_sck, init_mosi, init_cs_n;
    wire init_rst_n_o_w;

    w5500_init #(
        .CLK_HZ             (INIT_CLK_HZ),
        .SPI_DIV            (SPI_DIV_INIT),
        .MAC_ADDR           (MAC_ADDR),
        .SRC_IP             (SRC_IP),
        .SUBNET_MASK        (SUBNET_MASK),
        .GATEWAY_IP         (GATEWAY_IP),
        .DST_IP             (DST_IP),
        .SRC_PORT           (SRC_PORT),
        .DST_PORT           (DST_PORT),
        .CONNECT_TIMEOUT_MS (CONNECT_TIMEOUT_MS)
    ) u_init (
        .clk           (clk),
        .rst_n         (rst_n),
        .w5500_sck     (init_sck),
        .w5500_mosi    (init_mosi),
        .w5500_miso    (w5500_miso),
        .w5500_cs_n    (init_cs_n),
        .w5500_rst_n_o (init_rst_n_o_w),
        .init_done     (init_done),
        .init_error    (init_error),
        .versionr      (versionr),
        .sn_sr_last    (sn_sr_last),
        .step          (init_step)
    );

    wire stream_sck, stream_mosi, stream_cs_n;

    eit_w5500_streamer #(
        .SPI_DIV       (SPI_DIV_STREAM),
        .BATCH_SAMPLES (BATCH_SAMPLES),
        .DEPTH         (FIFO_DEPTH),
        .BACKOFF_CYC   (BACKOFF_CYC)
    ) u_streamer (
        .clk          (clk),
        .rst_n        (rst_n),
        .prod_clk     (prod_clk),
        .prod_rst_n   (prod_rst_n),
        .cordic_valid (cordic_valid),
        .cordic_mag_body    (cordic_mag_body),
        .cordic_phase_body  (cordic_phase_body),
        .cordic_mag_ref     (cordic_mag_ref),
        .cordic_phase_ref   (cordic_phase_ref),
        .cordic_delta_phase (cordic_delta_phase),
        .socket_ready (init_done),
        .w5500_sck    (stream_sck),
        .w5500_mosi   (stream_mosi),
        .w5500_miso   (w5500_miso),
        .w5500_cs_n   (stream_cs_n),
        .fifo_overflow(fifo_overflow),
        .streamer_busy(streamer_busy),
        .samples_sent (samples_sent),
        .batches_sent (batches_sent),
        .last_tx_fsr  (last_tx_fsr),
        .last_tx_wr   (last_tx_wr)
    );

    assign w5500_sck     = init_done ? stream_sck   : init_sck;
    assign w5500_mosi    = init_done ? stream_mosi  : init_mosi;
    assign w5500_cs_n    = init_done ? stream_cs_n  : init_cs_n;
    assign w5500_rst_n_o = init_rst_n_o_w;

endmodule
