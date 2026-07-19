// w5500_bringup.v - W5500 bring-up routine for initial SPI/link testing.
module w5500_bringup #(
    parameter integer CLK_HZ     = 50_000_000,
    parameter integer SPI_DIV    = 5
)(
    input  wire       clk,
    input  wire       rst_n,

    output wire       w5500_sck,
    output wire       w5500_mosi,
    input  wire       w5500_miso,
    output reg        w5500_cs_n,
    output reg        w5500_rst_n,

    output reg        led_ok,
    output reg        led_fail,
    output reg  [7:0] last_versionr,
    output reg [15:0] success_count,
    output reg [15:0] fail_count
);

    localparam integer RST_HOLD_CYC = CLK_HZ / 1000;
    localparam integer RST_WAIT_CYC = CLK_HZ / 20;
    localparam integer POLL_GAP_CYC = CLK_HZ / 10;
    localparam integer CNT_W        = 32;

    reg        spi_start;
    reg  [7:0] spi_tx;
    wire       spi_done;
    wire [7:0] spi_rx;
    wire       spi_busy;
    wire       spi_sck, spi_mosi;

    spi_master #(.CLK_DIV(SPI_DIV)) u_spi (
        .clk      (clk),
        .rst_n    (rst_n),
        .start    (spi_start),
        .tx_byte  (spi_tx),
        .done     (spi_done),
        .rx_byte  (spi_rx),
        .busy     (spi_busy),
        .sck      (spi_sck),
        .mosi     (spi_mosi),
        .miso     (w5500_miso)
    );

    assign w5500_sck  = spi_sck;
    assign w5500_mosi = spi_mosi;

    localparam [3:0]
        S_POR        = 4'd0,
        S_RST_HOLD   = 4'd1,
        S_RST_WAIT   = 4'd2,
        S_IDLE       = 4'd3,
        S_TX_ADDR_H  = 4'd4,
        S_TX_ADDR_L  = 4'd5,
        S_TX_CTRL    = 4'd6,
        S_TX_DUMMY   = 4'd7,
        S_CHECK      = 4'd8,
        S_GAP        = 4'd9;

    reg [3:0]         state;
    reg [CNT_W-1:0]   cnt;
    reg [7:0]         byte_to_send;
    reg               wait_done;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state         <= S_POR;
            cnt           <= 0;
            w5500_cs_n    <= 1'b1;
            w5500_rst_n   <= 1'b0;
            spi_start     <= 1'b0;
            spi_tx        <= 8'h00;
            wait_done     <= 1'b0;
            led_ok        <= 1'b0;
            led_fail      <= 1'b0;
            last_versionr <= 8'h00;
            success_count <= 16'd0;
            fail_count    <= 16'd0;
        end else begin
            spi_start <= 1'b0;

            case (state)
                S_POR: begin
                    w5500_rst_n <= 1'b0;
                    cnt         <= 0;
                    state       <= S_RST_HOLD;
                end

                S_RST_HOLD: begin

                    if (cnt == RST_HOLD_CYC - 1) begin
                        w5500_rst_n <= 1'b1;
                        cnt         <= 0;
                        state       <= S_RST_WAIT;
                    end else cnt <= cnt + 1;
                end

                S_RST_WAIT: begin

                    if (cnt == RST_WAIT_CYC - 1) begin
                        cnt   <= 0;
                        state <= S_IDLE;
                    end else cnt <= cnt + 1;
                end

                S_IDLE: begin

                    w5500_cs_n <= 1'b0;
                    spi_tx     <= 8'h00;
                    spi_start  <= 1'b1;
                    wait_done  <= 1'b1;
                    state      <= S_TX_ADDR_H;
                end

                S_TX_ADDR_H: begin
                    if (wait_done && spi_done) begin
                        wait_done <= 1'b0;
                        spi_tx    <= 8'h39;
                        spi_start <= 1'b1;
                        wait_done <= 1'b1;
                        state     <= S_TX_ADDR_L;
                    end
                end

                S_TX_ADDR_L: begin
                    if (wait_done && spi_done) begin
                        wait_done <= 1'b0;
                        spi_tx    <= 8'h00;
                        spi_start <= 1'b1;
                        wait_done <= 1'b1;
                        state     <= S_TX_CTRL;
                    end
                end

                S_TX_CTRL: begin
                    if (wait_done && spi_done) begin
                        wait_done <= 1'b0;
                        spi_tx    <= 8'hFF;
                        spi_start <= 1'b1;
                        wait_done <= 1'b1;
                        state     <= S_TX_DUMMY;
                    end
                end

                S_TX_DUMMY: begin
                    if (wait_done && spi_done) begin
                        wait_done     <= 1'b0;
                        last_versionr <= spi_rx;
                        w5500_cs_n    <= 1'b1;
                        state         <= S_CHECK;
                    end
                end

                S_CHECK: begin
                    if (last_versionr == 8'h04) begin
                        led_ok        <= 1'b1;
                        led_fail      <= 1'b0;
                        success_count <= success_count + 1;
                    end else begin
                        led_ok     <= 1'b0;
                        led_fail   <= 1'b1;
                        fail_count <= fail_count + 1;
                    end
                    cnt   <= 0;
                    state <= S_GAP;
                end

                S_GAP: begin

                    if (cnt == POLL_GAP_CYC - 1) begin
                        state <= S_IDLE;
                    end else cnt <= cnt + 1;
                end

                default: state <= S_POR;
            endcase
        end
    end

endmodule
