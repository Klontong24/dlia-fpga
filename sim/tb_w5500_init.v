// tb_w5500_init.v - Testbench for w5500_init.
`timescale 1ns/1ps

module tb_w5500_init;

    localparam integer CLK_HZ_SIM = 100_000;
    localparam real    CLK_PERIOD_NS = 20.0;

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #(CLK_PERIOD_NS/2.0) clk = ~clk;

    initial begin
        #100; rst_n = 1'b1;
    end

    localparam [47:0] TB_MAC      = 48'h02_AA_BB_CC_DD_EE;
    localparam [31:0] TB_SRC_IP   = 32'hC0_A8_07_64;
    localparam [31:0] TB_SUBNET   = 32'hFF_FF_FF_00;
    localparam [31:0] TB_GW       = 32'hC0_A8_07_01;
    localparam [31:0] TB_DST_IP   = 32'hC0_A8_07_0A;
    localparam [15:0] TB_SRC_PORT = 16'd6000;
    localparam [15:0] TB_DST_PORT = 16'd5050;

    wire       w5500_sck, w5500_mosi;
    reg        w5500_miso = 1'b0;
    wire       w5500_cs_n, w5500_rst_n_o;
    wire       init_done, init_error;
    wire [7:0] versionr, sn_sr_last, phycfgr;
    wire [4:0] dut_step;

    w5500_init #(
        .CLK_HZ              (CLK_HZ_SIM),
        .SPI_DIV             (2),
        .MAC_ADDR            (TB_MAC),
        .SRC_IP              (TB_SRC_IP),
        .SUBNET_MASK         (TB_SUBNET),
        .GATEWAY_IP          (TB_GW),
        .DST_IP              (TB_DST_IP),
        .SRC_PORT            (TB_SRC_PORT),
        .DST_PORT            (TB_DST_PORT),
        .CONNECT_TIMEOUT_MS  (50),
        .PHY_LINK_TIMEOUT_MS (100)
    ) dut (
        .clk           (clk),
        .rst_n         (rst_n),
        .w5500_sck     (w5500_sck),
        .w5500_mosi    (w5500_mosi),
        .w5500_miso    (w5500_miso),
        .w5500_cs_n    (w5500_cs_n),
        .w5500_rst_n_o (w5500_rst_n_o),
        .init_done     (init_done),
        .init_error    (init_error),
        .versionr      (versionr),
        .sn_sr_last    (sn_sr_last),
        .phycfgr       (phycfgr),
        .step          (dut_step)
    );

    reg [47:0] cap_shar    = 48'h0;
    reg [31:0] cap_subr    = 32'h0;
    reg [31:0] cap_gar     = 32'h0;
    reg [31:0] cap_sipr    = 32'h0;
    reg [7:0]  cap_sn_mr   = 8'h0;
    reg [15:0] cap_sn_port = 16'h0;
    reg [31:0] cap_sn_dipr = 32'h0;
    reg [15:0] cap_sn_dport= 16'h0;

    reg [7:0]  sn_sr              = 8'h00;
    integer    open_poll_count    = 0;
    integer    connect_poll_count = 0;
    integer    connect_attempt    = 0;
    localparam integer OPEN_LATENCY_POLLS    = 2;
    localparam integer CONNECT_LATENCY_POLLS = 3;
    localparam integer FAIL_FIRST_N_CONNECTS = 1;

    reg [7:0]  rx_byte;
    reg [2:0]  bit_idx;
    reg [7:0]  byte_idx;
    reg [15:0] addr_base;
    reg [15:0] cur_addr;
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
                    16'h0003: bfm_read_byte = sn_sr;
                    default:  bfm_read_byte = 8'h00;
                endcase
            end else begin
                bfm_read_byte = 8'h00;
            end
        end
    endfunction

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

                        case (data)
                            8'h01: begin
                                $display("[%0t] BFM: Sn_CR = OPEN", $time);
                                open_poll_count    = 0;
                                sn_sr              = 8'h00;
                            end
                            8'h04: begin
                                connect_attempt    = connect_attempt + 1;
                                $display("[%0t] BFM: Sn_CR = CONNECT (attempt %0d)",
                                    $time, connect_attempt);
                                connect_poll_count = 0;
                                sn_sr              = 8'h15;
                            end
                            default: $display("[%0t] BFM: Sn_CR = 0x%02h (other)", $time, data);
                        endcase
                    end
                    16'h0004: cap_sn_port[15:8]  = data;
                    16'h0005: cap_sn_port[7:0]   = data;
                    16'h000C: cap_sn_dipr[31:24] = data;
                    16'h000D: cap_sn_dipr[23:16] = data;
                    16'h000E: cap_sn_dipr[15:8]  = data;
                    16'h000F: cap_sn_dipr[7:0]   = data;
                    16'h0010: cap_sn_dport[15:8] = data;
                    16'h0011: cap_sn_dport[7:0]  = data;
                    default: ;
                endcase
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
                    if (connect_attempt <= FAIL_FIRST_N_CONNECTS) begin

                        sn_sr = 8'h00;
                        $display("[%0t] BFM: Sn_SR -> SOCK_CLOSED (attempt %0d failed)",
                            $time, connect_attempt);
                    end else begin
                        sn_sr = 8'h17;
                        $display("[%0t] BFM: Sn_SR -> SOCK_ESTABLISHED (0x17)", $time);
                    end
                end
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
    initial begin
        errors  = 0;
        wait_us = 0;

        while ((init_done !== 1'b1) && (init_error !== 1'b1) && (wait_us < 500)) begin
            #1000;
            wait_us = wait_us + 1;
        end
        if (init_done !== 1'b1 && init_error !== 1'b1)
            $display("[%0t] *** Wall-clock timeout — init never finished", $time);

        #1000;

        $display("");
        $display("================================================================");
        $display("  TEST RESULTS — tb_w5500_init");
        $display("================================================================");
        $display("  init_done       = %b", init_done);
        $display("  init_error      = %b", init_error);
        $display("  versionr        = 0x%02h (expected 0x04)", versionr);
        $display("  sn_sr_last      = 0x%02h (expected 0x17)", sn_sr_last);
        $display("  cap_shar        = 0x%012h (expected 0x%012h)", cap_shar, TB_MAC);
        $display("  cap_subr        = 0x%08h (expected 0x%08h)", cap_subr, TB_SUBNET);
        $display("  cap_gar         = 0x%08h (expected 0x%08h)", cap_gar, TB_GW);
        $display("  cap_sipr        = 0x%08h (expected 0x%08h)", cap_sipr, TB_SRC_IP);
        $display("  cap_sn_mr       = 0x%02h (expected 0x21 = TCP | ND)", cap_sn_mr);
        $display("  cap_sn_port     = 0x%04h (expected 0x%04h)", cap_sn_port, TB_SRC_PORT);
        $display("  cap_sn_dipr     = 0x%08h (expected 0x%08h)", cap_sn_dipr, TB_DST_IP);
        $display("  cap_sn_dport    = 0x%04h (expected 0x%04h)", cap_sn_dport, TB_DST_PORT);
        $display("  phycfgr         = 0x%02h (LNK bit expected 1)", phycfgr);

        if (init_done   !== 1'b1)    errors = errors + 1;
        if (init_error  !== 1'b0)    errors = errors + 1;
        if (versionr    !== 8'h04)   errors = errors + 1;
        if (sn_sr_last  !== 8'h17)   errors = errors + 1;
        if (cap_shar    !== TB_MAC)  errors = errors + 1;
        if (cap_subr    !== TB_SUBNET) errors = errors + 1;
        if (cap_gar     !== TB_GW)   errors = errors + 1;
        if (cap_sipr    !== TB_SRC_IP) errors = errors + 1;
        if (cap_sn_mr   !== 8'h21)   errors = errors + 1;
        if (cap_sn_port !== TB_SRC_PORT) errors = errors + 1;
        if (cap_sn_dipr !== TB_DST_IP)   errors = errors + 1;
        if (cap_sn_dport!== TB_DST_PORT) errors = errors + 1;
        if (phycfgr[0]  !== 1'b1)    errors = errors + 1;

        $display("  errors          = %0d", errors);
        $display("================================================================");
        if (errors == 0) $display("  STATUS: PASS");
        else             $display("  STATUS: FAIL");
        $display("");

        $stop;
    end

endmodule
