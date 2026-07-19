// tb_eit_w5500_streamer.v - Testbench for eit_w5500_streamer.
`timescale 1ns/1ps

module tb_eit_w5500_streamer;

    localparam real CLK_PERIOD_NS  = 20.0;
    localparam real PROD_PERIOD_NS = 14.0;

    reg clk        = 1'b0;
    reg prod_clk   = 1'b0;
    reg rst_n      = 1'b0;
    reg prod_rst_n = 1'b0;
    reg socket_ready = 1'b0;

    always #(CLK_PERIOD_NS/2.0)  clk      = ~clk;
    always #(PROD_PERIOD_NS/2.0) prod_clk = ~prod_clk;

    initial begin
        #200;
        rst_n      = 1'b1;
        prod_rst_n = 1'b1;
        #400;
        socket_ready = 1'b1;
    end

    integer prod_period_cyc  = 2000;
    reg     producer_enable  = 1'b1;

    reg [23:0]        sample_idx;
    reg signed [31:0] cordic_mag_body, cordic_phase_body;
    reg signed [31:0] cordic_mag_ref,  cordic_phase_ref;
    reg signed [31:0] cordic_delta_phase;
    reg               cordic_valid;
    reg [15:0]        prod_cnt;

    always @(posedge prod_clk or negedge prod_rst_n) begin
        if (!prod_rst_n) begin
            sample_idx         <= 24'd0;
            cordic_valid       <= 1'b0;
            prod_cnt           <= 16'd0;
            cordic_mag_body    <= 32'sd0;
            cordic_phase_body  <= 32'sd0;
            cordic_mag_ref     <= 32'sd0;
            cordic_phase_ref   <= 32'sd0;
            cordic_delta_phase <= 32'sd0;
        end else begin
            cordic_valid <= 1'b0;
            if (!producer_enable) begin
                prod_cnt <= 16'd0;
            end else if (prod_cnt >= prod_period_cyc - 1) begin
                prod_cnt           <= 16'd0;
                cordic_mag_body    <= {8'hA0, sample_idx};
                cordic_phase_body  <= {8'hB0, sample_idx};
                cordic_mag_ref     <= {8'hC0, sample_idx};
                cordic_phase_ref   <= {8'hD0, sample_idx};
                cordic_delta_phase <= {8'hE0, sample_idx};
                cordic_valid       <= 1'b1;
                sample_idx         <= sample_idx + 24'd1;
            end else begin
                prod_cnt <= prod_cnt + 16'd1;
            end
        end
    end

    wire        w5500_sck, w5500_mosi, w5500_cs_n;
    reg         w5500_miso = 1'b0;
    wire        fifo_overflow, streamer_busy, socket_lost;
    wire [31:0] samples_sent;
    wire [15:0] batches_sent, last_tx_fsr, last_tx_wr, send_timeouts;
    wire [7:0]  last_sn_sr;

    eit_w5500_streamer #(
        .SPI_DIV         (1),
        .BATCH_SAMPLES   (4),
        .DEPTH           (16),
        .BACKOFF_CYC     (100),
        .IR_TIMEOUT_CYC  (5_000)
    ) dut (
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
        .socket_ready (socket_ready),
        .w5500_sck    (w5500_sck),
        .w5500_mosi   (w5500_mosi),
        .w5500_miso   (w5500_miso),
        .w5500_cs_n   (w5500_cs_n),
        .fifo_overflow(fifo_overflow),
        .streamer_busy(streamer_busy),
        .samples_sent (samples_sent),
        .batches_sent (batches_sent),
        .last_tx_fsr  (last_tx_fsr),
        .last_tx_wr   (last_tx_wr),
        .send_timeouts(send_timeouts),
        .socket_lost  (socket_lost),
        .last_sn_sr   (last_sn_sr)
    );

    reg [15:0] sn_tx_wr;
    reg [7:0]  sn_cr;
    reg [7:0]  sn_ir;
    reg [7:0]  bfm_sn_sr = 8'h17;

    reg        bfm_sendok_enable = 1'b1;

    reg [7:0]  sn_tx_buf [0:16383];

    reg  [15:0] bfm_buf_cap    = 16'h4000;
    reg  [31:0] bfm_link_ticks = 32'd5;
    reg  [31:0] bytes_added    = 32'd0;
    reg  [31:0] bytes_drained  = 32'd0;
    reg  [31:0] link_tick_cnt  = 32'd0;

    wire [31:0] in_flight_w = bytes_added - bytes_drained;
    wire [15:0] sn_tx_fsr   = (in_flight_w >= {16'd0, bfm_buf_cap})
                            ? 16'd0
                            : (bfm_buf_cap - in_flight_w[15:0]);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            bytes_drained <= 32'd0;
            link_tick_cnt <= 32'd0;
        end else begin
            if (link_tick_cnt >= bfm_link_ticks - 32'd1) begin
                link_tick_cnt <= 32'd0;
                if (bytes_added != bytes_drained)
                    bytes_drained <= bytes_drained + 32'd1;
            end else begin
                link_tick_cnt <= link_tick_cnt + 32'd1;
            end
        end
    end

    reg [7:0]  rx_byte;
    reg [2:0]  bit_idx;
    reg [7:0]  byte_idx;
    reg [15:0] addr_base;
    reg [7:0]  ctrl;
    reg [4:0]  bsb;
    reg        rwb;
    reg [15:0] cur_addr;
    reg [7:0]  tx_byte;

    integer    bytes_received_total;
    integer    pattern_errors;
    integer    overrun_drops;
    integer    send_cmd_seq;
    reg [15:0] last_send_old_wr;
    reg        expect_pattern_continuous = 1'b1;

    initial begin
        sn_tx_wr             = 16'h0000;
        sn_cr                = 8'h00;
        sn_ir                = 8'h00;
        rx_byte              = 8'h00;
        bit_idx              = 3'd0;
        byte_idx             = 8'd0;
        addr_base            = 16'h0000;
        ctrl                 = 8'h00;
        bsb                  = 5'd0;
        rwb                  = 1'b0;
        cur_addr             = 16'h0000;
        tx_byte              = 8'hAB;
        bytes_received_total = 0;
        pattern_errors       = 0;
        overrun_drops        = 0;
        send_cmd_seq         = 0;
        last_send_old_wr     = 16'h0000;
    end

    function [7:0] bfm_read_byte;
        input [4:0]  in_bsb;
        input [15:0] in_addr;
        begin
            if (in_bsb == 5'd1) begin
                case (in_addr)
                    16'h0001: bfm_read_byte = sn_cr;
                    16'h0002: bfm_read_byte = sn_ir;
                    16'h0003: bfm_read_byte = bfm_sn_sr;
                    16'h0020: bfm_read_byte = sn_tx_fsr[15:8];
                    16'h0021: bfm_read_byte = sn_tx_fsr[7:0];
                    16'h0024: bfm_read_byte = sn_tx_wr[15:8];
                    16'h0025: bfm_read_byte = sn_tx_wr[7:0];
                    default:  bfm_read_byte = 8'h00;
                endcase
            end else begin
                bfm_read_byte = 8'h00;
            end
        end
    endfunction

    task check_byte;
        input integer global_idx;
        input [7:0]   got;
        reg [23:0] sample_n;
        reg [4:0]  off;
        reg [7:0]  tag;
        reg [31:0] field;
        reg [7:0]  expected;
        begin
            sample_n = global_idx / 20;
            off      = global_idx % 20;
            case (off / 4)
                3'd0: tag = 8'hA0;
                3'd1: tag = 8'hB0;
                3'd2: tag = 8'hC0;
                3'd3: tag = 8'hD0;
                default: tag = 8'hE0;
            endcase
            field = {tag, sample_n};
            case (off % 4)
                2'd0: expected = field[31:24];
                2'd1: expected = field[23:16];
                2'd2: expected = field[15:8];
                default: expected = field[7:0];
            endcase
            if (got !== expected) begin
                if (expect_pattern_continuous) begin
                    $display("[%0t] *** MISMATCH at byte %0d (sample %0d off %0d): got 0x%02h expected 0x%02h",
                        $time, global_idx, sample_n, off, got, expected);
                    pattern_errors = pattern_errors + 1;
                end else begin

                    overrun_drops = overrun_drops + 1;
                end
            end
        end
    endtask

    task bfm_write_byte;
        input [4:0]  in_bsb;
        input [15:0] in_addr;
        input [7:0]  data;
        begin
            if (in_bsb == 5'd1) begin
                case (in_addr)
                    16'h0001: begin
                        sn_cr = data;
                        if (data == 8'h20) begin

                            $display("[%0t] BFM: SEND cmd. new WR=0x%04h (+%0d bytes since last)  in_flight≈%0d",
                                $time, sn_tx_wr, sn_tx_wr - last_send_old_wr, in_flight_w);
                            bytes_added      = bytes_added + (sn_tx_wr - last_send_old_wr);
                            last_send_old_wr = sn_tx_wr;
                            send_cmd_seq     = send_cmd_seq + 1;
                            sn_cr            = 8'h00;

                            if (bfm_sendok_enable)
                                sn_ir = sn_ir | 8'h10;
                        end
                    end
                    16'h0002: begin

                        sn_ir = sn_ir & ~data;
                    end
                    16'h0024: sn_tx_wr[15:8] = data;
                    16'h0025: sn_tx_wr[7:0]  = data;
                    default: ;
                endcase
            end else if (in_bsb == 5'd2) begin
                sn_tx_buf[in_addr & 16'h3FFF] = data;
                check_byte(bytes_received_total, data);
                bytes_received_total = bytes_received_total + 1;
            end
        end
    endtask

    always @(negedge w5500_cs_n) begin
        rx_byte      = 8'h00;
        bit_idx      = 3'd0;
        byte_idx     = 8'd0;
        ctrl         = 8'h00;
        bsb          = 5'd0;
        rwb          = 1'b0;
        cur_addr     = 16'h0000;
        addr_base    = 16'h0000;
        tx_byte      = 8'hAB;
        w5500_miso  <= 1'b0;
    end

    always @(posedge w5500_sck) begin
        if (!w5500_cs_n) begin
            rx_byte[7 - bit_idx] = w5500_mosi;
            if (bit_idx == 3'd7) begin
                bit_idx = 3'd0;
                case (byte_idx)
                    8'd0: addr_base[15:8] = rx_byte;
                    8'd1: addr_base[7:0]  = rx_byte;
                    8'd2: begin
                        ctrl     = rx_byte;
                        bsb      = ctrl[7:3];
                        rwb      = ctrl[2];
                        cur_addr = addr_base;

                        if (rwb == 1'b0)
                            tx_byte = bfm_read_byte(bsb, cur_addr);
                    end
                    default: begin
                        if (rwb == 1'b1) begin
                            bfm_write_byte(bsb, cur_addr, rx_byte);
                            cur_addr = cur_addr + 16'd1;
                        end else begin
                            cur_addr = cur_addr + 16'd1;
                            tx_byte  = bfm_read_byte(bsb, cur_addr);
                        end
                    end
                endcase
                byte_idx = byte_idx + 8'd1;
            end else begin
                bit_idx = bit_idx + 3'd1;
            end
        end
    end

    always @(negedge w5500_sck) begin
        if (!w5500_cs_n)
            w5500_miso <= tx_byte[7 - bit_idx];
    end

    integer phaseA_batches_end;
    integer phaseA_errors_end;
    integer phaseB_batches_end;
    integer phaseB_errors_end;
    reg     phaseC_overflow_observed = 1'b0;

    always @(posedge clk) if (fifo_overflow) phaseC_overflow_observed <= 1'b1;

    initial begin

        wait (rst_n === 1'b1 && socket_ready === 1'b1);
        #5_000;

        $display("");
        $display("=== PHASE A: nominal (16 KB cap, fast link) ===");
        bfm_buf_cap     = 16'h4000;
        bfm_link_ticks  = 32'd5;
        prod_period_cyc = 2000;
        #500_000;
        phaseA_batches_end = batches_sent;
        phaseA_errors_end  = pattern_errors;
        $display("[%0t] End of Phase A: batches=%0d errors=%0d overflow=%b",
            $time, batches_sent, pattern_errors, fifo_overflow);

        $display("");
        $display("=== PHASE B: backpressure (cap=200 B, slow link) ===");
        bfm_buf_cap    = 16'd200;
        bfm_link_ticks = 32'd100;

        #800_000;
        phaseB_batches_end = batches_sent;
        phaseB_errors_end  = pattern_errors;
        $display("[%0t] End of Phase B: batches=%0d errors=%0d overflow=%b last_tx_fsr=0x%04h",
            $time, batches_sent, pattern_errors, fifo_overflow, last_tx_fsr);

        $display("");
        $display("=== PHASE C: overrun (producer >> SPI) ===");
        bfm_buf_cap               = 16'h4000;
        bfm_link_ticks            = 32'd5;
        expect_pattern_continuous = 1'b0;
        prod_period_cyc           = 50;
        #300_000;
        $display("[%0t] End of Phase C: overflow=%b (latched %b)",
            $time, fifo_overflow, phaseC_overflow_observed);

        $display("");
        $display("=== PHASE D: drain ===");
        producer_enable = 1'b0;

        #250_000;

        while (streamer_busy === 1'b1) #1_000;
        #5_000;
        $display("[%0t] End of Phase D: streamer_busy=%b", $time, streamer_busy);

        $display("");
        $display("=== PHASE E: simulate Sn_SR drop (host disconnect) ===");
        producer_enable           = 1'b1;
        prod_period_cyc           = 2000;
        bfm_sn_sr                 = 8'h1C;
        expect_pattern_continuous = 1'b0;
        #500_000;
        $display("[%0t] End of Phase E: socket_lost=%b last_sn_sr=0x%02h",
            $time, socket_lost, last_sn_sr);

        $display("");
        $display("================================================================");
        $display("  TEST RESULTS — tb_eit_w5500_streamer");
        $display("================================================================");
        $display("  Phase A batches            = %0d (errors %0d)",
            phaseA_batches_end, phaseA_errors_end);
        $display("  Phase B batches (delta)    = %0d (errors delta %0d)",
            phaseB_batches_end - phaseA_batches_end,
            phaseB_errors_end - phaseA_errors_end);
        $display("  Phase C overflow latched   = %b", phaseC_overflow_observed);
        $display("  Total batches_sent (DUT)   = %0d", batches_sent);
        $display("  Total samples_sent (DUT)   = %0d", samples_sent);
        $display("  Total send_cmd_seq (BFM)   = %0d", send_cmd_seq);
        $display("  Total bytes_received       = %0d", bytes_received_total);
        $display("  pattern_errors             = %0d (A+B only)", pattern_errors);
        $display("  overrun_drops (C, info)    = %0d", overrun_drops);
        $display("  last_tx_fsr (DUT, end)     = 0x%04h", last_tx_fsr);
        $display("  last_tx_wr  (DUT, end)     = 0x%04h", last_tx_wr);
        $display("  send_timeouts (DUT)        = %0d", send_timeouts);
        $display("  socket_lost (DUT, end)     = %b", socket_lost);
        $display("  last_sn_sr (DUT, end)      = 0x%02h", last_sn_sr);
        $display("================================================================");

        if (pattern_errors == 0
            && phaseA_batches_end >= 3
            && (phaseB_batches_end - phaseA_batches_end) >= 1
            && phaseC_overflow_observed === 1'b1
            && send_cmd_seq == batches_sent
            && bytes_received_total == samples_sent * 20
            && send_timeouts == 16'd0
            && socket_lost === 1'b1
            && last_sn_sr == 8'h1C)
            $display("  STATUS: PASS");
        else
            $display("  STATUS: FAIL");
        $display("");

        $stop;
    end

endmodule
