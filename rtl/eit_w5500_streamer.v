// eit_w5500_streamer.v - Streams CORDIC results to the W5500 over TCP (20 bytes/sample at 100 kSPS).
module eit_w5500_streamer #(
    parameter integer SPI_DIV       = 1,
    parameter integer BATCH_SAMPLES = 64,
    parameter integer DEPTH         = 256,
    parameter integer BACKOFF_CYC   = 50_000,
    parameter integer SPI_WDT_CYC   = 200_000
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

    input  wire        socket_ready,

    output wire        w5500_sck,
    output wire        w5500_mosi,
    input  wire        w5500_miso,
    output reg         w5500_cs_n,

    output wire        fifo_overflow,
    output reg         streamer_busy,
    output reg  [31:0] samples_sent,
    output reg  [15:0] batches_sent,
    output reg  [15:0] last_tx_fsr,
    output reg  [15:0] last_tx_wr
);

    `include "w5500_regs.vh"

    localparam integer SAMPLE_W    = 160;
    localparam integer SAMPLE_BYTES = SAMPLE_W / 8;
    localparam integer BATCH_BYTES  = BATCH_SAMPLES * SAMPLE_BYTES;
    localparam integer PTR_W        = $clog2(DEPTH);

    wire [SAMPLE_W-1:0] sample_word = { cordic_mag_body,
                                        cordic_phase_body,
                                        cordic_mag_ref,
                                        cordic_phase_ref,
                                        cordic_delta_phase };

    wire               fifo_wrfull;
    wire               fifo_overflow_int;
    wire [SAMPLE_W-1:0] fifo_q;
    wire               fifo_rdvalid;
    wire               fifo_rdempty;
    wire [PTR_W:0]     fifo_rd_fill;
    reg                fifo_rdreq;
    wire               fifo_aclr = ~rst_n | ~prod_rst_n;

    async_fifo_gray #(
        .WIDTH (SAMPLE_W),
        .DEPTH (DEPTH)
    ) u_fifo (
        .aclr               (fifo_aclr),
        .wrclk              (prod_clk),
        .wrreq              (cordic_valid),
        .wdata              (sample_word),
        .wrfull             (fifo_wrfull),
        .overflow_sticky_wr (fifo_overflow_int),
        .rdclk              (clk),
        .rdreq              (fifo_rdreq),
        .q                  (fifo_q),
        .rdvalid            (fifo_rdvalid),
        .rdempty            (fifo_rdempty),
        .rd_fill            (fifo_rd_fill)
    );

    assign fifo_overflow = fifo_overflow_int;

    reg        spi_start;
    reg  [7:0] spi_tx;
    wire       spi_done;
    wire [7:0] spi_rx;
    wire       spi_busy;

    spi_master #(.CLK_DIV(SPI_DIV)) u_spi (
        .clk     (clk),
        .rst_n   (rst_n),
        .start   (spi_start),
        .tx_byte (spi_tx),
        .done    (spi_done),
        .rx_byte (spi_rx),
        .busy    (spi_busy),
        .sck     (w5500_sck),
        .mosi    (w5500_mosi),
        .miso    (w5500_miso)
    );

    localparam [3:0]
        S_IDLE       = 4'd0,
        S_RD_FSR     = 4'd1,
        S_AFT_FSR    = 4'd2,
        S_BACKOFF    = 4'd3,
        S_RD_WR      = 4'd4,
        S_AFT_WR     = 4'd5,
        S_WR_HDR     = 4'd6,
        S_WR_DAT     = 4'd7,
        S_AFT_DAT    = 4'd8,
        S_UPD_WR     = 4'd9,
        S_AFT_UPD    = 4'd10,
        S_SEND_CMD   = 4'd11,
        S_AFT_SEND   = 4'd12;

    localparam integer GAP_CYC = 8;

    reg [3:0]            state;
    reg [7:0]            bcnt;
    reg                  wait_done;
    reg [15:0]           gap_cnt;
    reg [25:0]           backoff_cnt;
    reg [31:0]           spi_wdt;

    reg [15:0]           tx_fsr;
    reg [15:0]           tx_wr;
    reg [15:0]           tx_wr_new;
    reg [15:0]           sample_cnt;
    reg [4:0]            word_bcnt;
    reg [SAMPLE_W-1:0]   word_sr;
    reg                  load_pending;

    reg  [7:0] burst_byte;
    always @(*) begin
        burst_byte = 8'h00;
        case (state)

            S_RD_FSR: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h20;
                8'd2: burst_byte = W5500_CTRL_S0_REG_RD;
                default: burst_byte = 8'hFF;
            endcase

            S_RD_WR: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h24;
                8'd2: burst_byte = W5500_CTRL_S0_REG_RD;
                default: burst_byte = 8'hFF;
            endcase

            S_WR_HDR: case (bcnt)
                8'd0: burst_byte = tx_wr[15:8];
                8'd1: burst_byte = tx_wr[7:0];
                default: burst_byte = W5500_CTRL_S0_TX_WR;
            endcase

            S_UPD_WR: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h24;
                8'd2: burst_byte = W5500_CTRL_S0_REG_WR;
                8'd3: burst_byte = tx_wr_new[15:8];
                default: burst_byte = tx_wr_new[7:0];
            endcase

            S_SEND_CMD: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h01;
                8'd2: burst_byte = W5500_CTRL_S0_REG_WR;
                default: burst_byte = W5500_CMD_SEND;
            endcase

            default: burst_byte = 8'h00;
        endcase
    end

    function [7:0] last_bcnt_for;
        input [3:0] s;
        case (s)
            S_RD_FSR:   last_bcnt_for = 8'd4;
            S_RD_WR:    last_bcnt_for = 8'd4;
            S_WR_HDR:   last_bcnt_for = 8'd2;
            S_UPD_WR:   last_bcnt_for = 8'd4;
            S_SEND_CMD: last_bcnt_for = 8'd3;
            default:    last_bcnt_for = 8'd0;
        endcase
    endfunction

    wire is_last_byte = (bcnt == last_bcnt_for(state));

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state          <= S_IDLE;
            bcnt           <= 8'd0;
            wait_done      <= 1'b0;
            spi_start      <= 1'b0;
            spi_tx         <= 8'h00;
            w5500_cs_n     <= 1'b1;
            gap_cnt        <= 16'd0;
            backoff_cnt    <= 26'd0;
            spi_wdt        <= 32'd0;
            tx_fsr         <= 16'd0;
            tx_wr          <= 16'd0;
            tx_wr_new      <= 16'd0;
            sample_cnt     <= 16'd0;
            word_bcnt      <= 5'd0;
            word_sr        <= {SAMPLE_W{1'b0}};
            load_pending   <= 1'b0;
            fifo_rdreq     <= 1'b0;
            streamer_busy  <= 1'b0;
            samples_sent   <= 32'd0;
            batches_sent   <= 16'd0;
            last_tx_fsr    <= 16'd0;
            last_tx_wr     <= 16'd0;
        end else begin

            spi_start    <= 1'b0;
            fifo_rdreq   <= 1'b0;
            samples_sent <= samples_sent;
            batches_sent <= batches_sent;
            last_tx_fsr  <= last_tx_fsr;
            last_tx_wr   <= last_tx_wr;

            case (state)

                S_IDLE: begin
                    w5500_cs_n    <= 1'b1;
                    streamer_busy <= 1'b0;
                    bcnt          <= 8'd0;
                    wait_done     <= 1'b0;
                    sample_cnt    <= 16'd0;

                    if (socket_ready && (fifo_rd_fill >= BATCH_SAMPLES)) begin

                        w5500_cs_n    <= 1'b0;
                        streamer_busy <= 1'b1;
                        state         <= S_RD_FSR;
                    end
                end

                S_RD_FSR, S_RD_WR, S_WR_HDR, S_UPD_WR, S_SEND_CMD: begin
                    if (!wait_done) begin
                        spi_tx    <= burst_byte;
                        spi_start <= 1'b1;
                        wait_done <= 1'b1;
                    end else if (spi_done) begin
                        wait_done <= 1'b0;

                        case (state)
                            S_RD_FSR: begin
                                if (bcnt == 8'd3) tx_fsr[15:8] <= spi_rx;
                                if (bcnt == 8'd4) tx_fsr[7:0]  <= spi_rx;
                            end
                            S_RD_WR: begin
                                if (bcnt == 8'd3) tx_wr[15:8]  <= spi_rx;
                                if (bcnt == 8'd4) tx_wr[7:0]   <= spi_rx;
                            end
                            default: ;
                        endcase

                        if (is_last_byte) begin
                            bcnt <= 8'd0;

                            case (state)
                                S_RD_FSR: begin
                                    w5500_cs_n <= 1'b1;
                                    gap_cnt    <= 16'd0;
                                    state      <= S_AFT_FSR;
                                end
                                S_RD_WR: begin
                                    w5500_cs_n <= 1'b1;
                                    gap_cnt    <= 16'd0;
                                    state      <= S_AFT_WR;
                                end
                                S_WR_HDR: begin

                                    sample_cnt   <= 16'd0;
                                    word_bcnt    <= 5'd0;
                                    fifo_rdreq   <= 1'b1;
                                    load_pending <= 1'b1;
                                    state        <= S_WR_DAT;
                                end
                                S_UPD_WR: begin
                                    w5500_cs_n <= 1'b1;
                                    gap_cnt    <= 16'd0;
                                    state      <= S_AFT_UPD;
                                end
                                S_SEND_CMD: begin
                                    w5500_cs_n   <= 1'b1;
                                    gap_cnt      <= 16'd0;
                                    samples_sent <= samples_sent + BATCH_SAMPLES;
                                    batches_sent <= batches_sent + 16'd1;
                                    state        <= S_AFT_SEND;
                                end
                                default: state <= S_IDLE;
                            endcase
                        end else begin
                            bcnt <= bcnt + 8'd1;
                        end
                    end
                end

                S_WR_DAT: begin
                    if (load_pending) begin

                        if (fifo_rdvalid) begin
                            word_sr      <= fifo_q;
                            word_bcnt    <= 5'd0;
                            load_pending <= 1'b0;
                        end
                    end else if (!wait_done) begin
                        spi_tx    <= word_sr[SAMPLE_W-1 -: 8];
                        spi_start <= 1'b1;
                        wait_done <= 1'b1;
                    end else if (spi_done) begin
                        wait_done <= 1'b0;

                        if (word_bcnt == SAMPLE_BYTES - 1) begin

                            if (sample_cnt == BATCH_SAMPLES - 1) begin

                                w5500_cs_n <= 1'b1;
                                gap_cnt    <= 16'd0;
                                tx_wr_new  <= tx_wr + BATCH_BYTES[15:0];
                                state      <= S_AFT_DAT;
                            end else begin
                                sample_cnt   <= sample_cnt + 16'd1;
                                fifo_rdreq   <= 1'b1;
                                load_pending <= 1'b1;
                            end
                        end else begin
                            word_bcnt <= word_bcnt + 5'd1;
                            word_sr   <= {word_sr[SAMPLE_W-9:0], 8'h00};
                        end
                    end
                end

                S_AFT_FSR: begin
                    if (gap_cnt == GAP_CYC - 1) begin
                        last_tx_fsr <= tx_fsr;

                        if (tx_fsr >= BATCH_BYTES[15:0]) begin
                            w5500_cs_n <= 1'b0;
                            state      <= S_RD_WR;
                        end else begin
                            backoff_cnt <= 26'd0;
                            state       <= S_BACKOFF;
                        end
                    end else gap_cnt <= gap_cnt + 16'd1;
                end

                S_BACKOFF: begin
                    if (backoff_cnt == BACKOFF_CYC - 1) begin
                        gap_cnt    <= 16'd0;
                        w5500_cs_n <= 1'b0;
                        state      <= S_RD_FSR;
                    end else backoff_cnt <= backoff_cnt + 26'd1;
                end

                S_AFT_WR: begin
                    if (gap_cnt == GAP_CYC - 1) begin
                        last_tx_wr <= tx_wr;
                        w5500_cs_n <= 1'b0;
                        state      <= S_WR_HDR;
                    end else gap_cnt <= gap_cnt + 16'd1;
                end

                S_AFT_DAT: begin
                    if (gap_cnt == GAP_CYC - 1) begin
                        w5500_cs_n <= 1'b0;
                        state      <= S_UPD_WR;
                    end else gap_cnt <= gap_cnt + 16'd1;
                end

                S_AFT_UPD: begin
                    if (gap_cnt == GAP_CYC - 1) begin
                        w5500_cs_n <= 1'b0;
                        state      <= S_SEND_CMD;
                    end else gap_cnt <= gap_cnt + 16'd1;
                end

                S_AFT_SEND: begin
                    if (gap_cnt == GAP_CYC - 1) begin
                        state <= S_IDLE;
                    end else gap_cnt <= gap_cnt + 16'd1;
                end

                default: state <= S_IDLE;
            endcase

            if (wait_done && !spi_done) begin
                if (spi_wdt >= SPI_WDT_CYC - 1) begin
                    wait_done  <= 1'b0;
                    w5500_cs_n <= 1'b1;
                    spi_wdt    <= 32'd0;
                    state      <= S_IDLE;
                end else begin
                    spi_wdt <= spi_wdt + 32'd1;
                end
            end else begin
                spi_wdt <= 32'd0;
            end
        end
    end

endmodule
