// tb_w5500_data_link.v - Testbench for the W5500 data-link path.
`timescale 1ns/1ps

module tb_w5500_data_link;

    localparam real CLK_PERIOD_NS   = 20.0;
    localparam real PROD_PERIOD_NS  = 14.0;

    reg clk        = 1'b0;
    reg prod_clk   = 1'b0;
    reg rst_n      = 1'b0;
    reg prod_rst_n = 1'b0;

    always #(CLK_PERIOD_NS/2.0)  clk      = ~clk;
    always #(PROD_PERIOD_NS/2.0) prod_clk = ~prod_clk;

    initial begin
        #200;
        rst_n      = 1'b1;
        prod_rst_n = 1'b1;
    end

    localparam [47:0] TB_MAC      = 48'h02_11_22_33_44_55;
    localparam [31:0] TB_SRC_IP   = 32'hC0_A8_0A_64;
    localparam [31:0] TB_SUBNET   = 32'hFF_FF_FF_00;
    localparam [31:0] TB_GW       = 32'hC0_A8_0A_01;
    localparam [31:0] TB_DST_IP   = 32'hC0_A8_0A_0A;
    localparam [15:0] TB_SRC_PORT = 16'd7100;
    localparam [15:0] TB_DST_PORT = 16'd7200;

    localparam integer INIT_SIM_CLK_HZ = 100_000;

    integer prod_period_cyc = 2000;
    reg     producer_enable = 1'b1;

    reg [23:0] sample_idx;
    reg signed [31:0] cordic_mag_body, cordic_phase_body;
    reg signed [31:0] cordic_mag_ref,  cordic_phase_ref;
    reg signed [31:0] cordic_delta_phase;
    reg               cordic_valid;
    reg [15:0]        prod_cnt;

    always @(posedge prod_clk or negedge prod_rst_n) begin
        if (!prod_rst_n) begin
            sample_idx <= 0; cordic_valid <= 0; prod_cnt <= 0;
            cordic_mag_body    <= 0; cordic_phase_body <= 0;
            cordic_mag_ref     <= 0; cordic_phase_ref  <= 0;
            cordic_delta_phase <= 0;
        end else begin
            cordic_valid <= 1'b0;
            if (!producer_enable) begin
                prod_cnt <= 0;
            end else if (prod_cnt >= prod_period_cyc - 1) begin
                prod_cnt           <= 0;
                cordic_mag_body    <= {8'hA0, sample_idx};
                cordic_phase_body  <= {8'hB0, sample_idx};
                cordic_mag_ref     <= {8'hC0, sample_idx};
                cordic_phase_ref   <= {8'hD0, sample_idx};
                cordic_delta_phase <= {8'hE0, sample_idx};
                cordic_valid       <= 1'b1;
                sample_idx         <= sample_idx + 24'd1;
            end else prod_cnt <= prod_cnt + 16'd1;
        end
    end

    wire        w5500_sck, w5500_mosi, w5500_cs_n, w5500_rst_n_o;
    reg         w5500_miso = 1'b0;
    wire        init_done, init_error;
    wire [7:0]  versionr, sn_sr_last;
    wire [4:0]  init_step;
    wire        fifo_overflow, streamer_busy, socket_lost;
    wire [31:0] samples_sent;
    wire [15:0] batches_sent, last_tx_fsr, last_tx_wr, send_timeouts;
    wire [7:0]  last_sn_sr, phycfgr;

    w5500_data_link #(
        .INIT_CLK_HZ        (INIT_SIM_CLK_HZ),
        .SPI_DIV_INIT       (2),
        .SPI_DIV_STREAM     (1),
        .MAC_ADDR           (TB_MAC),
        .SRC_IP             (TB_SRC_IP),
        .SUBNET_MASK        (TB_SUBNET),
        .GATEWAY_IP         (TB_GW),
        .DST_IP             (TB_DST_IP),
        .SRC_PORT           (TB_SRC_PORT),
        .DST_PORT           (TB_DST_PORT),
        .CONNECT_TIMEOUT_MS (50),
        .BATCH_SAMPLES      (4),
        .FIFO_DEPTH         (16),
        .BACKOFF_CYC        (100)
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
        .w5500_sck    (w5500_sck),
        .w5500_mosi   (w5500_mosi),
        .w5500_miso   (w5500_miso),
        .w5500_cs_n   (w5500_cs_n),
        .w5500_rst_n_o(w5500_rst_n_o),
        .init_done    (init_done),
        .init_error   (init_error),
        .versionr     (versionr),
        .sn_sr_last   (sn_sr_last),
        .phycfgr      (phycfgr),
        .init_step    (init_step),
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

    reg [47:0] cap_shar    = 0;
    reg [31:0] cap_subr    = 0;
    reg [31:0] cap_gar     = 0;
    reg [31:0] cap_sipr    = 0;
    reg [7:0]  cap_sn_mr   = 0;
    reg [15:0] cap_sn_port = 0;
    reg [31:0] cap_sn_dipr = 0;
    reg [15:0] cap_sn_dport= 0;

    reg [7:0]  sn_sr = 8'h00;
    integer    open_poll_count    = 0;
    integer    connect_poll_count = 0;
    localparam integer OPEN_LATENCY_POLLS    = 2;
    localparam integer CONNECT_LATENCY_POLLS = 3;

    reg [15:0] sn_tx_wr = 16'h0000;
    reg [7:0]  sn_cr    = 8'h00;
    reg [7:0]  sn_ir    = 8'h00;
    reg [7:0]  sn_tx_buf [0:16383];
    reg [15:0] last_send_old_wr = 16'h0000;

    integer    bytes_received_total = 0;
    integer    pattern_errors       = 0;
    integer    send_cmd_seq         = 0;
    wire [15:0] sn_tx_fsr           = 16'h4000;

    reg [7:0]  rx_byte;
    reg [2:0]  bit_idx;
    reg [7:0]  byte_idx;
    reg [15:0] addr_base, cur_addr;
    reg [7:0]  ctrl;
    reg [4:0]  bsb;
    reg        rwb;
    reg [7:0]  tx_byte;

    initial begin
        rx_byte = 0; bit_idx = 0; byte_idx = 0;
        addr_base = 0; cur_addr = 0; ctrl = 0; bsb = 0; rwb = 0;
        tx_byte = 8'hAB;
    end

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

    function [7:0] bfm_read_byte;
        input [4:0]  in_bsb;
        input [15:0] in_addr;
        begin
            if (in_bsb == 5'd0) begin
                case (in_addr)
                    16'h002E: bfm_read_byte = 8'h01;
                    16'h0039: bfm_read_byte = 8'h04;
                    default:  bfm_read_byte = 8'h00;
                endcase
            end else if (in_bsb == 5'd1) begin
                case (in_addr)
                    16'h0001: bfm_read_byte = sn_cr;
                    16'h0002: bfm_read_byte = sn_ir;
                    16'h0003: bfm_read_byte = sn_sr;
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
                $display("[%0t] *** MISMATCH at byte %0d (sample %0d off %0d): got 0x%02h expected 0x%02h",
                    $time, global_idx, sample_n, off, got, expected);
                pattern_errors = pattern_errors + 1;
            end
        end
    endtask

    task on_sr_poll;
        begin
            if (sn_sr == 8'h00) begin
                open_poll_count = open_poll_count + 1;
                if (open_poll_count >= OPEN_LATENCY_POLLS) begin
                    sn_sr = 8'h13;
                    $display("[%0t] BFM: Sn_SR -> SOCK_INIT (0x13)", $time);
                end
            end else if (sn_sr == 8'h15) begin
                connect_poll_count = connect_poll_count + 1;
                if (connect_poll_count >= CONNECT_LATENCY_POLLS) begin
                    sn_sr = 8'h17;
                    $display("[%0t] BFM: Sn_SR -> SOCK_ESTABLISHED (0x17)", $time);
                end
            end
        end
    endtask

    task bfm_write_byte;
        input [4:0]  in_bsb;
        input [15:0] in_addr;
        input [7:0]  data;
        begin
            if (in_bsb == 5'd0) begin
                case (in_addr)
                    16'h0001: cap_gar[31:24] = data;
                    16'h0002: cap_gar[23:16] = data;
                    16'h0003: cap_gar[15:8]  = data;
                    16'h0004: cap_gar[7:0]   = data;
                    16'h0005: cap_subr[31:24]= data;
                    16'h0006: cap_subr[23:16]= data;
                    16'h0007: cap_subr[15:8] = data;
                    16'h0008: cap_subr[7:0]  = data;
                    16'h0009: cap_shar[47:40]= data;
                    16'h000A: cap_shar[39:32]= data;
                    16'h000B: cap_shar[31:24]= data;
                    16'h000C: cap_shar[23:16]= data;
                    16'h000D: cap_shar[15:8] = data;
                    16'h000E: cap_shar[7:0]  = data;
                    16'h000F: cap_sipr[31:24]= data;
                    16'h0010: cap_sipr[23:16]= data;
                    16'h0011: cap_sipr[15:8] = data;
                    16'h0012: cap_sipr[7:0]  = data;
                    default: ;
                endcase
            end else if (in_bsb == 5'd1) begin
                case (in_addr)
                    16'h0000: cap_sn_mr = data;
                    16'h0001: begin
                        sn_cr = data;
                        case (data)
                            8'h01: begin
                                $display("[%0t] BFM: Sn_CR = OPEN", $time);
                                open_poll_count = 0;
                                sn_sr           = 8'h00;
                            end
                            8'h04: begin
                                $display("[%0t] BFM: Sn_CR = CONNECT", $time);
                                connect_poll_count = 0;
                                sn_sr              = 8'h15;
                            end
                            8'h20: begin
                                $display("[%0t] BFM: SEND cmd. new WR=0x%04h (+%0d bytes)",
                                    $time, sn_tx_wr, sn_tx_wr - last_send_old_wr);
                                last_send_old_wr = sn_tx_wr;
                                send_cmd_seq     = send_cmd_seq + 1;
                                sn_cr            = 8'h00;

                                sn_ir            = sn_ir | 8'h10;
                            end
                            default: ;
                        endcase
                    end
                    16'h0002: begin

                        sn_ir = sn_ir & ~data;
                    end
                    16'h0004: cap_sn_port[15:8]  = data;
                    16'h0005: cap_sn_port[7:0]   = data;
                    16'h000C: cap_sn_dipr[31:24] = data;
                    16'h000D: cap_sn_dipr[23:16] = data;
                    16'h000E: cap_sn_dipr[15:8]  = data;
                    16'h000F: cap_sn_dipr[7:0]   = data;
                    16'h0010: cap_sn_dport[15:8] = data;
                    16'h0011: cap_sn_dport[7:0]  = data;
                    16'h0024: sn_tx_wr[15:8]     = data;
                    16'h0025: sn_tx_wr[7:0]      = data;
                    default: ;
                endcase
            end else if (in_bsb == 5'd2) begin
                sn_tx_buf[in_addr & 16'h3FFF] = data;
                check_byte(bytes_received_total, data);
                bytes_received_total = bytes_received_total + 1;
            end
        end
    endtask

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
                        if (rwb == 1'b0) begin
                            if (bsb == 5'd1 && cur_addr == 16'h0003) on_sr_poll();
                            tx_byte = bfm_read_byte(bsb, cur_addr);
                        end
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

    integer errors;
    integer wait_us;
    integer batches_after_init;
    integer batches_pre_drop;
    integer batches_at_drop_detect;
    integer batches_post_reconnect;
    integer recover_wait_us;
    reg     fifo_overflow_pre_F;

    initial begin
        errors  = 0;
        wait_us = 0;

        while ((init_done !== 1'b1) && (init_error !== 1'b1) && (wait_us < 500)) begin
            #1000;
            wait_us = wait_us + 1;
        end
        $display("[%0t] init_done=%b init_error=%b (wait_us=%0d)",
            $time, init_done, init_error, wait_us);

        batches_after_init = batches_sent;
        #1_500_000;
        producer_enable = 1'b0;
        #250_000;
        while (streamer_busy === 1'b1) #1000;
        #5_000;

        $display("");
        $display("=== PHASE F: drop (detect-only, no auto-reconnect) ===");
        batches_pre_drop    = batches_sent;
        fifo_overflow_pre_F = fifo_overflow;
        producer_enable     = 1'b1;
        sn_sr               = 8'h1C;
        $display("[%0t] PHASE F start: forcing Sn_SR=0x1C, batches_sent=%0d",
            $time, batches_sent);

        wait_us = 0;
        while ((socket_lost !== 1'b1) && (wait_us < 400)) begin
            #1000;
            wait_us = wait_us + 1;
        end
        batches_at_drop_detect = batches_sent;
        $display("[%0t] socket_lost=%b after %0d us  last_sn_sr=0x%02h  batches=%0d",
            $time, socket_lost, wait_us, last_sn_sr, batches_sent);

        #500_000;
        batches_post_reconnect = batches_sent;
        $display("[%0t] After 500us pause: batches=%0d (delta from detect: %0d)  init_done=%b",
            $time, batches_sent, batches_post_reconnect - batches_at_drop_detect, init_done);

        producer_enable = 1'b0;
        #250_000;

        #5_000;

        $display("");
        $display("================================================================");
        $display("  TEST RESULTS — tb_w5500_data_link");
        $display("================================================================");
        $display("  init_done            = %b", init_done);
        $display("  init_error           = %b", init_error);
        $display("  versionr             = 0x%02h (expected 0x04)", versionr);
        $display("  sn_sr_last           = 0x%02h (expected 0x17)", sn_sr_last);
        $display("  cap_shar             = 0x%012h (expected 0x%012h)", cap_shar, TB_MAC);
        $display("  cap_sipr             = 0x%08h (expected 0x%08h)", cap_sipr, TB_SRC_IP);
        $display("  cap_sn_dipr          = 0x%08h (expected 0x%08h)", cap_sn_dipr, TB_DST_IP);
        $display("  cap_sn_port          = 0x%04h (expected 0x%04h)", cap_sn_port, TB_SRC_PORT);
        $display("  cap_sn_dport         = 0x%04h (expected 0x%04h)", cap_sn_dport, TB_DST_PORT);
        $display("  cap_sn_mr            = 0x%02h (expected 0x21 = TCP | ND)", cap_sn_mr);
        $display("  phycfgr              = 0x%02h (LNK bit expected 1)", phycfgr);
        $display("  pattern_errors       = %0d", pattern_errors);
        $display("  bytes_received_total = %0d", bytes_received_total);
        $display("  batches_sent (DUT)   = %0d", batches_sent);
        $display("  samples_sent (DUT)   = %0d", samples_sent);
        $display("  send_cmd_seq (BFM)   = %0d", send_cmd_seq);
        $display("  send_timeouts (DUT)  = %0d", send_timeouts);
        $display("  fifo_overflow        = %b", fifo_overflow);
        $display("  ── Phase F (drop+reconnect) ──────────────────────────────────");
        $display("  batches_pre_drop       = %0d", batches_pre_drop);
        $display("  batches_at_drop_detect = %0d", batches_at_drop_detect);
        $display("  batches_post_reconnect = %0d", batches_post_reconnect);
        $display("  socket_lost (end)      = %b (expected 1 = sticky after drop)",
            socket_lost);
        $display("  last_sn_sr (end)       = 0x%02h (expected 0x1c = captured drop)",
            last_sn_sr);
        $display("  fifo_overflow_pre_F    = %b (expected 0 = clean before Phase F)",
            fifo_overflow_pre_F);
        $display("================================================================");

        if (init_done   !== 1'b1)        errors = errors + 1;
        if (init_error  !== 1'b0)        errors = errors + 1;
        if (versionr    !== 8'h04)       errors = errors + 1;
        if (sn_sr_last  !== 8'h17)       errors = errors + 1;
        if (cap_shar    !== TB_MAC)      errors = errors + 1;
        if (cap_subr    !== TB_SUBNET)   errors = errors + 1;
        if (cap_gar     !== TB_GW)       errors = errors + 1;
        if (cap_sipr    !== TB_SRC_IP)   errors = errors + 1;
        if (cap_sn_mr   !== 8'h21)       errors = errors + 1;
        if (cap_sn_port !== TB_SRC_PORT) errors = errors + 1;
        if (cap_sn_dipr !== TB_DST_IP)   errors = errors + 1;
        if (cap_sn_dport!== TB_DST_PORT) errors = errors + 1;
        if (phycfgr[0]  !== 1'b1)        errors = errors + 1;
        if (pattern_errors != 0)         errors = errors + 1;
        if (batches_sent < 3)            errors = errors + 1;
        if (bytes_received_total != samples_sent * 20) errors = errors + 1;
        if (send_cmd_seq != batches_sent) errors = errors + 1;
        if (send_timeouts !== 16'd0)     errors = errors + 1;

        if (fifo_overflow_pre_F !== 1'b0) errors = errors + 1;

        if (socket_lost !== 1'b1)        errors = errors + 1;
        if (last_sn_sr  !== 8'h1C)       errors = errors + 1;
        if (batches_post_reconnect != batches_at_drop_detect)
            errors = errors + 1;

        if (errors == 0) $display("  STATUS: PASS");
        else             $display("  STATUS: FAIL (%0d errors)", errors);
        $display("");

        $stop;
    end

endmodule
