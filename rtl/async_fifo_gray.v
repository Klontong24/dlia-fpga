// async_fifo_gray.v - Asynchronous FIFO with gray-code pointers for clock-domain crossing.
module async_fifo_gray #(
    parameter integer WIDTH = 14,
    parameter integer DEPTH = 16,
    parameter integer PTR_W = $clog2(DEPTH)
)(
    input  wire              aclr,

    input  wire              wrclk,
    input  wire              wrreq,
    input  wire [WIDTH-1:0]  wdata,
    output reg               wrfull,
    output reg               overflow_sticky_wr,

    input  wire              rdclk,
    input  wire              rdreq,
    output reg  [WIDTH-1:0]  q,
    output reg               rdvalid,
    output reg               rdempty,
    output wire [PTR_W:0]    rd_fill
);

    function [PTR_W:0] bin2gray;
        input [PTR_W:0] b;
        begin
            bin2gray = b ^ (b >> 1);
        end
    endfunction

    function [PTR_W:0] gray2bin;
        input [PTR_W:0] g;
        integer i;
        begin
            gray2bin = g;
            for (i = 1; i <= PTR_W; i = i + 1)
                gray2bin = gray2bin ^ (g >> i);
        end
    endfunction

    reg [WIDTH-1:0]  mem [0:DEPTH-1];
    reg [PTR_W:0]    wp_bin,  wp_gray;
    reg [PTR_W:0]    rp_bin,  rp_gray;
    reg [PTR_W:0]    rp_gray_r1, rp_gray_r2;
    reg [PTR_W:0]    wp_gray_r1, wp_gray_r2;

    wire             do_write     = wrreq && !wrfull;
    wire             do_read      = rdreq && !rdempty;
    wire [PTR_W:0]   wp_bin_next  = wp_bin + do_write;
    wire [PTR_W:0]   wp_gray_next = bin2gray(wp_bin_next);
    wire [PTR_W:0]   rp_bin_next  = rp_bin + do_read;
    wire [PTR_W:0]   rp_gray_next = bin2gray(rp_bin_next);

    wire [PTR_W:0]   full_check =
        {~rp_gray_r2[PTR_W], ~rp_gray_r2[PTR_W-1], rp_gray_r2[PTR_W-2:0]};

    always @(posedge wrclk or posedge aclr) begin
        if (aclr) begin
            wp_bin             <= {(PTR_W+1){1'b0}};
            wp_gray            <= {(PTR_W+1){1'b0}};
            wrfull             <= 1'b0;
            overflow_sticky_wr <= 1'b0;
        end else begin

            if (wrreq && wrfull)
                overflow_sticky_wr <= 1'b1;

            if (do_write)
                mem[wp_bin[PTR_W-1:0]] <= wdata;

            wp_bin  <= wp_bin_next;
            wp_gray <= wp_gray_next;
            wrfull  <= (wp_gray_next == full_check);
        end
    end

    always @(posedge wrclk or posedge aclr) begin
        if (aclr) begin
            rp_gray_r1 <= {(PTR_W+1){1'b0}};
            rp_gray_r2 <= {(PTR_W+1){1'b0}};
        end else begin
            rp_gray_r1 <= rp_gray;
            rp_gray_r2 <= rp_gray_r1;
        end
    end

    always @(posedge rdclk or posedge aclr) begin
        if (aclr) begin
            rp_bin  <= {(PTR_W+1){1'b0}};
            rp_gray <= {(PTR_W+1){1'b0}};
            rdempty <= 1'b1;
            q       <= {WIDTH{1'b0}};
            rdvalid <= 1'b0;
        end else begin
            rdvalid <= do_read;
            if (do_read)
                q <= mem[rp_bin[PTR_W-1:0]];
            rp_bin  <= rp_bin_next;
            rp_gray <= rp_gray_next;
            rdempty <= (rp_gray_next == wp_gray_r2);
        end
    end

    always @(posedge rdclk or posedge aclr) begin
        if (aclr) begin
            wp_gray_r1 <= {(PTR_W+1){1'b0}};
            wp_gray_r2 <= {(PTR_W+1){1'b0}};
        end else begin
            wp_gray_r1 <= wp_gray;
            wp_gray_r2 <= wp_gray_r1;
        end
    end

    assign rd_fill = gray2bin(wp_gray_r2) - rp_bin;

endmodule
