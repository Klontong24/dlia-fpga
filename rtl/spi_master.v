// spi_master.v - Generic SPI master, Mode 0 (CPOL=0, CPHA=0).
module spi_master #(
    parameter integer CLK_DIV = 4
)(
    input  wire        clk,
    input  wire        rst_n,

    input  wire        start,
    input  wire [7:0]  tx_byte,
    output reg         done,
    output reg  [7:0]  rx_byte,
    output wire        busy,

    output reg         sck,
    output reg         mosi,
    input  wire        miso
);

    localparam integer CNT_W = $clog2(CLK_DIV + 1) + 1;

    reg              running;
    reg [CNT_W-1:0]  clk_cnt;
    reg [3:0]        bit_idx;
    reg [7:0]        tx_shreg;
    reg [7:0]        rx_shreg;

    assign busy = running;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            running  <= 1'b0;
            sck      <= 1'b0;
            mosi     <= 1'b0;
            done     <= 1'b0;
            clk_cnt  <= {CNT_W{1'b0}};
            bit_idx  <= 4'd0;
            tx_shreg <= 8'h00;
            rx_shreg <= 8'h00;
            rx_byte  <= 8'h00;
        end else begin
            done <= 1'b0;

            if (!running) begin
                sck <= 1'b0;
                if (start) begin
                    tx_shreg <= tx_byte;
                    mosi     <= tx_byte[7];
                    bit_idx  <= 4'd0;
                    clk_cnt  <= {CNT_W{1'b0}};
                    running  <= 1'b1;
                end
            end else begin
                clk_cnt <= clk_cnt + 1'b1;

                if (clk_cnt == CLK_DIV - 1 && sck == 1'b0) begin
                    sck      <= 1'b1;
                    rx_shreg <= {rx_shreg[6:0], miso};
                    clk_cnt  <= {CNT_W{1'b0}};
                end

                else if (clk_cnt == CLK_DIV - 1 && sck == 1'b1) begin
                    sck     <= 1'b0;
                    clk_cnt <= {CNT_W{1'b0}};

                    if (bit_idx == 4'd7) begin

                        rx_byte <= rx_shreg;
                        done    <= 1'b1;
                        running <= 1'b0;
                    end else begin
                        bit_idx  <= bit_idx + 1'b1;
                        tx_shreg <= {tx_shreg[6:0], 1'b0};
                        mosi     <= tx_shreg[6];
                    end
                end
            end
        end
    end

endmodule
