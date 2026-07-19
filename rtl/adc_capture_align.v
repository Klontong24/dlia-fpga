// adc_capture_align.v - Dual-ADC capture and sample-time alignment (ch A direct, ch B via async FIFO).
module adc_capture_align #(
    parameter integer FIFO_DEPTH   = 16,
    parameter integer TARGET_FILL  = 8,
    parameter integer SETTLE_CYC   = 32,
    parameter integer MAX_PIPE     = 32,
    parameter integer CH_A_LATENCY = 12
)(
    input  wire               ADA_DCO,
    input  wire               ADB_DCO,
    input  wire               pll_stable,
    input  wire               rst_n_ada,
    input  wire               rst_n_adb,
    input  wire signed [13:0] ADA_D,
    input  wire signed [13:0] ADB_D,
    output reg  signed [13:0] DATA_A,
    output reg  signed [13:0] DATA_B,
    output reg                cdc_overflow_err,
    output reg                align_locked
);

    localparam integer TF_SAFE =
        (TARGET_FILL < 1)              ? 1 :
        (TARGET_FILL > FIFO_DEPTH - 4) ? FIFO_DEPTH - 4 :
                                          TARGET_FILL;

    localparam integer CHA_SAFE =
        (CH_A_LATENCY < 1)        ? 1 :
        (CH_A_LATENCY > MAX_PIPE) ? MAX_PIPE :
                                     CH_A_LATENCY;

    localparam integer PTR_W = $clog2(FIFO_DEPTH);

    reg signed [13:0] DATA_B_adb;
    reg               wrreq_q;

    always @(posedge ADB_DCO or negedge rst_n_adb) begin
        if (!rst_n_adb) begin
            DATA_B_adb <= 14'sd0;
            wrreq_q    <= 1'b0;
        end else begin
            DATA_B_adb <= ADB_D;
            wrreq_q    <= 1'b1;
        end
    end

    wire signed [13:0] fifo_q;
    wire               fifo_rdvalid;
    wire               fifo_empty;
    wire               fifo_full;
    wire               overflow_sticky_wr;
    wire [PTR_W:0]     rd_fill;

    reg                read_armed;
    wire               rdreq_eff = read_armed && !fifo_empty;

    async_fifo_gray #(
        .WIDTH (14),
        .DEPTH (FIFO_DEPTH)
    ) u_cdc (
        .aclr               (~pll_stable),
        .wrclk              (ADB_DCO),
        .wrreq              (wrreq_q),
        .wdata              (DATA_B_adb),
        .wrfull             (fifo_full),
        .overflow_sticky_wr (overflow_sticky_wr),
        .rdclk              (ADA_DCO),
        .rdreq              (rdreq_eff),
        .q                  (fifo_q),
        .rdvalid            (fifo_rdvalid),
        .rdempty            (fifo_empty),
        .rd_fill            (rd_fill)
    );

    always @(posedge ADA_DCO or negedge rst_n_ada) begin
        if (!rst_n_ada)
            read_armed <= 1'b0;
        else if (!read_armed && rd_fill >= TF_SAFE[PTR_W:0])
            read_armed <= 1'b1;
    end

    reg overflow_s1, overflow_s2;
    always @(posedge ADA_DCO or negedge rst_n_ada) begin
        if (!rst_n_ada) begin
            overflow_s1      <= 1'b0;
            overflow_s2      <= 1'b0;
            cdc_overflow_err <= 1'b0;
        end else begin
            overflow_s1 <= overflow_sticky_wr;
            overflow_s2 <= overflow_s1;
            if (overflow_s2)
                cdc_overflow_err <= 1'b1;
        end
    end

    reg [7:0] settle_cnt;
    reg       settled;
    always @(posedge ADA_DCO or negedge rst_n_ada) begin
        if (!rst_n_ada) begin
            settle_cnt <= 8'd0;
            settled    <= 1'b0;
        end else if (read_armed && !settled) begin
            if (settle_cnt == SETTLE_CYC - 1)
                settled <= 1'b1;
            else
                settle_cnt <= settle_cnt + 8'd1;
        end
    end

    reg signed [13:0] DATA_A_pipe [0:MAX_PIPE-1];
    integer k;
    always @(posedge ADA_DCO or negedge rst_n_ada) begin
        if (!rst_n_ada) begin
            for (k = 0; k < MAX_PIPE; k = k + 1)
                DATA_A_pipe[k] <= 14'sd0;
        end else begin
            DATA_A_pipe[0] <= ADA_D;
            for (k = 1; k < MAX_PIPE; k = k + 1)
                DATA_A_pipe[k] <= DATA_A_pipe[k-1];
        end
    end

    wire signed [13:0] DATA_A_matched = DATA_A_pipe[CHA_SAFE - 1];

    always @(posedge ADA_DCO or negedge rst_n_ada) begin
        if (!rst_n_ada) begin
            DATA_A       <= 14'sd0;
            DATA_B       <= 14'sd0;
            align_locked <= 1'b0;
        end else begin
            DATA_A <= DATA_A_matched;
            if (fifo_rdvalid)
                DATA_B <= fifo_q;
            align_locked <= settled;
        end
    end

endmodule
