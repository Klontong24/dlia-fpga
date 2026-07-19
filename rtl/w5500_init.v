// w5500_init.v - Pure-RTL W5500 power-on init FSM (reset, VERSIONR check, MAC/IP, socket open+connect).
module w5500_init #(
    parameter integer CLK_HZ      = 50_000_000,
    parameter integer SPI_DIV     = 4,
    parameter [47:0]  MAC_ADDR    = 48'h02_00_00_00_00_01,
    parameter [31:0]  SRC_IP      = 32'hC0_A8_01_64,
    parameter [31:0]  SUBNET_MASK = 32'hFF_FF_FF_00,
    parameter [31:0]  GATEWAY_IP  = 32'hC0_A8_01_01,
    parameter [31:0]  DST_IP      = 32'hC0_A8_01_0A,
    parameter [15:0]  SRC_PORT    = 16'd5000,
    parameter [15:0]  DST_PORT    = 16'd5000,
    parameter integer KEEPALIVE_5S       = 2,
    parameter integer SPI_WDT_CYC        = 200_000,
    parameter integer CONNECT_TIMEOUT_MS = 5000
)(
    input  wire        clk,
    input  wire        rst_n,

    output wire        w5500_sck,
    output wire        w5500_mosi,
    input  wire        w5500_miso,
    output reg         w5500_cs_n,
    output reg         w5500_rst_n_o,

    output reg         init_done,
    output reg         init_error,
    output reg  [7:0]  versionr,
    output reg  [7:0]  sn_sr_last,
    output reg  [4:0]  step
);

    `include "w5500_regs.vh"

    localparam integer RST_HOLD_CYC    = CLK_HZ / 1000;
    localparam integer RST_WAIT_CYC    = CLK_HZ / 20;
    localparam integer POLL_RETRY_CYC  = CLK_HZ / 100;
    localparam integer TIMEOUT_CYC     = CLK_HZ / 1000 * CONNECT_TIMEOUT_MS;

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

    localparam [4:0]
        ST_POR          = 5'd0,
        ST_RST_HOLD     = 5'd1,
        ST_RST_WAIT     = 5'd2,
        ST_RD_VERSIONR  = 5'd3,
        ST_WR_SHAR      = 5'd4,
        ST_WR_SUBR      = 5'd5,
        ST_WR_GAR       = 5'd6,
        ST_WR_SIPR      = 5'd7,
        ST_WR_SN_MR     = 5'd8,
        ST_WR_SN_PORT   = 5'd9,
        ST_WR_SN_DIPR   = 5'd10,
        ST_WR_SN_DPORT  = 5'd11,
        ST_WR_CR_OPEN   = 5'd12,
        ST_RD_SR_OPEN   = 5'd13,
        ST_WR_CR_CONN   = 5'd14,
        ST_RD_SR_CONN   = 5'd15,
        ST_DONE         = 5'd16,
        ST_ERROR        = 5'd17,
        ST_GAP          = 5'd18,
        ST_POLL_WAIT    = 5'd19,
        ST_WR_TXBUF     = 5'd20,

        ST_WR_KPALVTR   = 5'd21;

    reg [7:0]  bcnt;
    reg [7:0]  burst_total;
    reg        wait_done;
    reg [15:0] gap_cnt;
    reg [31:0] retry_cnt;
    reg [31:0] timeout_cnt;
    reg [31:0] spi_wdt;
    reg [7:0]  capture_rx;

    reg [2:0]  txbuf_socket_idx;

    reg [7:0] burst_byte;

    localparam [7:0] CTRL_COMMON_WR = W5500_CTRL_COMMON_WR;
    localparam [7:0] CTRL_COMMON_RD = W5500_CTRL_COMMON_RD;
    localparam [7:0] CTRL_S0_REG_WR = W5500_CTRL_S0_REG_WR;
    localparam [7:0] CTRL_S0_REG_RD = W5500_CTRL_S0_REG_RD;

    always @(*) begin
        burst_byte = 8'h00;
        case (step)

            ST_RD_VERSIONR: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h39;
                8'd2: burst_byte = CTRL_COMMON_RD;
                default: burst_byte = 8'hFF;
            endcase

            ST_WR_SHAR: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h09;
                8'd2: burst_byte = CTRL_COMMON_WR;
                8'd3: burst_byte = MAC_ADDR[47:40];
                8'd4: burst_byte = MAC_ADDR[39:32];
                8'd5: burst_byte = MAC_ADDR[31:24];
                8'd6: burst_byte = MAC_ADDR[23:16];
                8'd7: burst_byte = MAC_ADDR[15:8];
                default: burst_byte = MAC_ADDR[7:0];
            endcase

            ST_WR_SUBR: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h05;
                8'd2: burst_byte = CTRL_COMMON_WR;
                8'd3: burst_byte = SUBNET_MASK[31:24];
                8'd4: burst_byte = SUBNET_MASK[23:16];
                8'd5: burst_byte = SUBNET_MASK[15:8];
                default: burst_byte = SUBNET_MASK[7:0];
            endcase

            ST_WR_GAR: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h01;
                8'd2: burst_byte = CTRL_COMMON_WR;
                8'd3: burst_byte = GATEWAY_IP[31:24];
                8'd4: burst_byte = GATEWAY_IP[23:16];
                8'd5: burst_byte = GATEWAY_IP[15:8];
                default: burst_byte = GATEWAY_IP[7:0];
            endcase

            ST_WR_SIPR: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h0F;
                8'd2: burst_byte = CTRL_COMMON_WR;
                8'd3: burst_byte = SRC_IP[31:24];
                8'd4: burst_byte = SRC_IP[23:16];
                8'd5: burst_byte = SRC_IP[15:8];
                default: burst_byte = SRC_IP[7:0];
            endcase

            ST_WR_SN_MR: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h00;
                8'd2: burst_byte = CTRL_S0_REG_WR;
                default: burst_byte = 8'h01;
            endcase

            ST_WR_SN_PORT: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h04;
                8'd2: burst_byte = CTRL_S0_REG_WR;
                8'd3: burst_byte = SRC_PORT[15:8];
                default: burst_byte = SRC_PORT[7:0];
            endcase

            ST_WR_SN_DIPR: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h0C;
                8'd2: burst_byte = CTRL_S0_REG_WR;
                8'd3: burst_byte = DST_IP[31:24];
                8'd4: burst_byte = DST_IP[23:16];
                8'd5: burst_byte = DST_IP[15:8];
                default: burst_byte = DST_IP[7:0];
            endcase

            ST_WR_SN_DPORT: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h10;
                8'd2: burst_byte = CTRL_S0_REG_WR;
                8'd3: burst_byte = DST_PORT[15:8];
                default: burst_byte = DST_PORT[7:0];
            endcase

            ST_WR_CR_OPEN: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h01;
                8'd2: burst_byte = CTRL_S0_REG_WR;
                default: burst_byte = 8'h01;
            endcase

            ST_WR_CR_CONN: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h01;
                8'd2: burst_byte = CTRL_S0_REG_WR;
                default: burst_byte = 8'h04;
            endcase

            ST_RD_SR_OPEN, ST_RD_SR_CONN: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h03;
                8'd2: burst_byte = CTRL_S0_REG_RD;
                default: burst_byte = 8'hFF;
            endcase

            ST_WR_TXBUF: case (bcnt)
                8'd0: burst_byte = 8'h00;
                8'd1: burst_byte = 8'h1F;
                8'd2: burst_byte = {txbuf_socket_idx, 5'b01100};
                default: burst_byte = (txbuf_socket_idx == 3'd0) ? 8'd16 : 8'd0;
            endcase

            ST_WR_KPALVTR: case (bcnt)
                8'd0: burst_byte = W5500_Sn_KPALVTR[15:8];
                8'd1: burst_byte = W5500_Sn_KPALVTR[7:0];
                8'd2: burst_byte = CTRL_S0_REG_WR;
                default: burst_byte = KEEPALIVE_5S[7:0];
            endcase

            default: burst_byte = 8'h00;
        endcase
    end

    function [7:0] total_bytes_for;
        input [4:0] s;
        case (s)
            ST_RD_VERSIONR: total_bytes_for = 8'd4;
            ST_WR_SHAR:     total_bytes_for = 8'd9;
            ST_WR_SUBR,
            ST_WR_GAR,
            ST_WR_SIPR,
            ST_WR_SN_DIPR:  total_bytes_for = 8'd7;
            ST_WR_SN_MR,
            ST_WR_KPALVTR,
            ST_WR_CR_OPEN,
            ST_WR_CR_CONN:  total_bytes_for = 8'd4;
            ST_WR_SN_PORT,
            ST_WR_SN_DPORT: total_bytes_for = 8'd5;
            ST_RD_SR_OPEN,
            ST_RD_SR_CONN:  total_bytes_for = 8'd4;
            ST_WR_TXBUF:    total_bytes_for = 8'd4;
            default:        total_bytes_for = 8'd0;
        endcase
    endfunction

    function is_spi_step;
        input [4:0] s;
        case (s)
            ST_RD_VERSIONR, ST_WR_SHAR, ST_WR_SUBR, ST_WR_GAR, ST_WR_SIPR,
            ST_WR_TXBUF, ST_WR_KPALVTR,
            ST_WR_SN_MR, ST_WR_SN_PORT, ST_WR_SN_DIPR, ST_WR_SN_DPORT,
            ST_WR_CR_OPEN, ST_RD_SR_OPEN, ST_WR_CR_CONN, ST_RD_SR_CONN:
                is_spi_step = 1'b1;
            default: is_spi_step = 1'b0;
        endcase
    endfunction

    reg [4:0] active_burst_step;

    localparam integer GAP_CYC = 16;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            step              <= ST_POR;
            active_burst_step <= ST_POR;
            bcnt              <= 8'd0;
            burst_total       <= 8'd0;
            wait_done         <= 1'b0;
            gap_cnt           <= 16'd0;
            retry_cnt         <= 32'd0;
            timeout_cnt       <= 32'd0;
            spi_wdt           <= 32'd0;
            capture_rx        <= 8'h00;
            spi_start         <= 1'b0;
            spi_tx            <= 8'h00;
            w5500_cs_n        <= 1'b1;
            w5500_rst_n_o     <= 1'b0;
            init_done         <= 1'b0;
            init_error        <= 1'b0;
            versionr          <= 8'h00;
            sn_sr_last        <= 8'h00;
            txbuf_socket_idx  <= 3'd0;
        end else begin

            spi_start <= 1'b0;

            case (step)

                ST_POR: begin
                    w5500_rst_n_o <= 1'b0;
                    w5500_cs_n    <= 1'b1;
                    retry_cnt     <= 32'd0;
                    step          <= ST_RST_HOLD;
                end

                ST_RST_HOLD: begin
                    if (retry_cnt >= RST_HOLD_CYC - 1) begin
                        w5500_rst_n_o <= 1'b1;
                        retry_cnt     <= 32'd0;
                        step          <= ST_RST_WAIT;
                    end else retry_cnt <= retry_cnt + 32'd1;
                end

                ST_RST_WAIT: begin
                    if (retry_cnt >= RST_WAIT_CYC - 1) begin
                        retry_cnt         <= 32'd0;
                        bcnt              <= 8'd0;
                        wait_done         <= 1'b0;
                        burst_total       <= total_bytes_for(ST_RD_VERSIONR);
                        active_burst_step <= ST_RD_VERSIONR;
                        w5500_cs_n        <= 1'b0;
                        step              <= ST_RD_VERSIONR;
                    end else retry_cnt <= retry_cnt + 32'd1;
                end

                ST_RD_VERSIONR, ST_WR_SHAR, ST_WR_SUBR, ST_WR_GAR, ST_WR_SIPR,
                ST_WR_TXBUF, ST_WR_KPALVTR,
                ST_WR_SN_MR, ST_WR_SN_PORT, ST_WR_SN_DIPR, ST_WR_SN_DPORT,
                ST_WR_CR_OPEN, ST_RD_SR_OPEN, ST_WR_CR_CONN, ST_RD_SR_CONN: begin
                    if (!wait_done) begin
                        spi_tx    <= burst_byte;
                        spi_start <= 1'b1;
                        wait_done <= 1'b1;
                    end else if (spi_done) begin
                        wait_done <= 1'b0;

                        if (bcnt == burst_total - 8'd1) begin
                            capture_rx <= spi_rx;

                            w5500_cs_n <= 1'b1;
                            bcnt       <= 8'd0;
                            gap_cnt    <= 16'd0;
                            step       <= ST_GAP;
                        end else begin
                            bcnt <= bcnt + 8'd1;
                        end
                    end
                end

                ST_GAP: begin
                    if (gap_cnt >= GAP_CYC - 1) begin

                        case (active_burst_step)
                            ST_RD_VERSIONR: begin
                                versionr <= capture_rx;
                                if (capture_rx != W5500_VERSION_VAL) begin
                                    step <= ST_ERROR;
                                end else begin
                                    bcnt              <= 8'd0;
                                    burst_total       <= total_bytes_for(ST_WR_SHAR);
                                    active_burst_step <= ST_WR_SHAR;
                                    w5500_cs_n        <= 1'b0;
                                    step              <= ST_WR_SHAR;
                                end
                            end

                            ST_WR_SHAR: begin
                                bcnt              <= 8'd0;
                                burst_total       <= total_bytes_for(ST_WR_SUBR);
                                active_burst_step <= ST_WR_SUBR;
                                w5500_cs_n        <= 1'b0;
                                step              <= ST_WR_SUBR;
                            end
                            ST_WR_SUBR: begin
                                bcnt              <= 8'd0;
                                burst_total       <= total_bytes_for(ST_WR_GAR);
                                active_burst_step <= ST_WR_GAR;
                                w5500_cs_n        <= 1'b0;
                                step              <= ST_WR_GAR;
                            end
                            ST_WR_GAR: begin
                                bcnt              <= 8'd0;
                                burst_total       <= total_bytes_for(ST_WR_SIPR);
                                active_burst_step <= ST_WR_SIPR;
                                w5500_cs_n        <= 1'b0;
                                step              <= ST_WR_SIPR;
                            end
                            ST_WR_SIPR: begin

                                bcnt              <= 8'd0;
                                burst_total       <= total_bytes_for(ST_WR_TXBUF);
                                active_burst_step <= ST_WR_TXBUF;
                                txbuf_socket_idx  <= 3'd0;
                                w5500_cs_n        <= 1'b0;
                                step              <= ST_WR_TXBUF;
                            end

                            ST_WR_TXBUF: begin
                                if (txbuf_socket_idx == 3'd7) begin

                                    bcnt              <= 8'd0;
                                    burst_total       <= total_bytes_for(ST_WR_SN_MR);
                                    active_burst_step <= ST_WR_SN_MR;
                                    w5500_cs_n        <= 1'b0;
                                    step              <= ST_WR_SN_MR;
                                end else begin

                                    bcnt              <= 8'd0;
                                    burst_total       <= total_bytes_for(ST_WR_TXBUF);
                                    active_burst_step <= ST_WR_TXBUF;
                                    txbuf_socket_idx  <= txbuf_socket_idx + 3'd1;
                                    w5500_cs_n        <= 1'b0;
                                    step              <= ST_WR_TXBUF;
                                end
                            end
                            ST_WR_SN_MR: begin
                                bcnt              <= 8'd0;
                                burst_total       <= total_bytes_for(ST_WR_SN_PORT);
                                active_burst_step <= ST_WR_SN_PORT;
                                w5500_cs_n        <= 1'b0;
                                step              <= ST_WR_SN_PORT;
                            end
                            ST_WR_SN_PORT: begin
                                bcnt              <= 8'd0;
                                burst_total       <= total_bytes_for(ST_WR_SN_DIPR);
                                active_burst_step <= ST_WR_SN_DIPR;
                                w5500_cs_n        <= 1'b0;
                                step              <= ST_WR_SN_DIPR;
                            end
                            ST_WR_SN_DIPR: begin
                                bcnt              <= 8'd0;
                                burst_total       <= total_bytes_for(ST_WR_SN_DPORT);
                                active_burst_step <= ST_WR_SN_DPORT;
                                w5500_cs_n        <= 1'b0;
                                step              <= ST_WR_SN_DPORT;
                            end
                            ST_WR_SN_DPORT: begin

                                bcnt              <= 8'd0;
                                burst_total       <= total_bytes_for(ST_WR_KPALVTR);
                                active_burst_step <= ST_WR_KPALVTR;
                                w5500_cs_n        <= 1'b0;
                                step              <= ST_WR_KPALVTR;
                            end
                            ST_WR_KPALVTR: begin
                                bcnt              <= 8'd0;
                                burst_total       <= total_bytes_for(ST_WR_CR_OPEN);
                                active_burst_step <= ST_WR_CR_OPEN;
                                w5500_cs_n        <= 1'b0;
                                step              <= ST_WR_CR_OPEN;
                            end
                            ST_WR_CR_OPEN: begin
                                bcnt              <= 8'd0;
                                burst_total       <= total_bytes_for(ST_RD_SR_OPEN);
                                active_burst_step <= ST_RD_SR_OPEN;
                                w5500_cs_n        <= 1'b0;
                                step              <= ST_RD_SR_OPEN;
                            end
                            ST_RD_SR_OPEN: begin
                                sn_sr_last <= capture_rx;
                                if (capture_rx == W5500_SOCK_INIT) begin

                                    bcnt              <= 8'd0;
                                    burst_total       <= total_bytes_for(ST_WR_CR_CONN);
                                    active_burst_step <= ST_WR_CR_CONN;
                                    w5500_cs_n        <= 1'b0;
                                    step              <= ST_WR_CR_CONN;
                                end else begin
                                    retry_cnt <= 32'd0;
                                    step      <= ST_POLL_WAIT;

                                    active_burst_step <= ST_RD_SR_OPEN;
                                end
                            end
                            ST_WR_CR_CONN: begin
                                bcnt              <= 8'd0;
                                burst_total       <= total_bytes_for(ST_RD_SR_CONN);
                                active_burst_step <= ST_RD_SR_CONN;
                                w5500_cs_n        <= 1'b0;
                                timeout_cnt       <= 32'd0;
                                step              <= ST_RD_SR_CONN;
                            end
                            ST_RD_SR_CONN: begin
                                sn_sr_last <= capture_rx;
                                if (capture_rx == W5500_SOCK_ESTABLISHED) begin

                                    step <= ST_DONE;
                                end else if (capture_rx == W5500_SOCK_CLOSED) begin

                                    bcnt              <= 8'd0;
                                    burst_total       <= total_bytes_for(ST_WR_CR_OPEN);
                                    active_burst_step <= ST_WR_CR_OPEN;
                                    w5500_cs_n        <= 1'b0;
                                    timeout_cnt       <= 32'd0;
                                    step              <= ST_WR_CR_OPEN;
                                end else if (timeout_cnt >= TIMEOUT_CYC - 1) begin

                                    step <= ST_ERROR;
                                end else begin
                                    retry_cnt <= 32'd0;
                                    step      <= ST_POLL_WAIT;
                                    active_burst_step <= ST_RD_SR_CONN;
                                end
                            end
                            default: step <= ST_ERROR;
                        endcase
                    end else begin
                        gap_cnt <= gap_cnt + 16'd1;
                    end
                end

                ST_POLL_WAIT: begin
                    if (retry_cnt >= POLL_RETRY_CYC - 1) begin

                        bcnt        <= 8'd0;
                        burst_total <= total_bytes_for(active_burst_step);
                        w5500_cs_n  <= 1'b0;
                        step        <= active_burst_step;
                    end else begin
                        retry_cnt <= retry_cnt + 32'd1;

                        if (active_burst_step == ST_RD_SR_CONN)
                            timeout_cnt <= timeout_cnt + 32'd1;
                    end
                end

                ST_DONE: begin
                    init_done  <= 1'b1;
                    w5500_cs_n <= 1'b1;

                end

                ST_ERROR: begin
                    init_error <= 1'b1;
                    w5500_cs_n <= 1'b1;
                end

                default: step <= ST_ERROR;
            endcase

            if (wait_done && !spi_done) begin
                if (spi_wdt >= SPI_WDT_CYC - 1) begin
                    step    <= ST_ERROR;
                    spi_wdt <= 32'd0;
                end else begin
                    spi_wdt <= spi_wdt + 32'd1;
                end
            end else begin
                spi_wdt <= 32'd0;
            end
        end
    end

endmodule
