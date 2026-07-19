// lock_in_accum.v - Lock-in accumulator: integer-period integration with output normalization.
module lock_in_accum #(
    parameter integer ACCUM_LEN   = 1500,
    parameter integer ACCUM_SHIFT = 11
)(
    input  wire        clk,
    input  wire        rst_n,
    input  wire        valid_in,

    input  wire signed [29:0] mixer_I_A,
    input  wire signed [29:0] mixer_Q_A,
    input  wire signed [29:0] mixer_I_ref,
    input  wire signed [29:0] mixer_Q_ref,

    output reg  signed [31:0] result_I_A,
    output reg  signed [31:0] result_Q_A,
    output reg  signed [31:0] result_I_ref,
    output reg  signed [31:0] result_Q_ref,
    output reg                new_data
);

    localparam ACCUM_W = 44;

    reg signed [ACCUM_W-1:0] acc_IA, acc_QA, acc_Ir, acc_Qr;
    reg [15:0] cnt;

    reg cnt_last;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) cnt_last <= 1'b0;
        else if (valid_in)
            cnt_last <= (cnt == ACCUM_LEN - 2);
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            acc_IA <= {ACCUM_W{1'b0}};  acc_QA <= {ACCUM_W{1'b0}};
            acc_Ir <= {ACCUM_W{1'b0}};  acc_Qr <= {ACCUM_W{1'b0}};
            cnt          <= 16'd0;
            result_I_A   <= 32'sd0;  result_Q_A   <= 32'sd0;
            result_I_ref <= 32'sd0;  result_Q_ref <= 32'sd0;
            new_data     <= 1'b0;
        end else begin
            new_data <= 1'b0;
            if (valid_in) begin
                if (cnt_last) begin

                    result_I_A   <= (acc_IA + mixer_I_A)  >>> ACCUM_SHIFT;
                    result_Q_A   <= (acc_QA + mixer_Q_A)  >>> ACCUM_SHIFT;
                    result_I_ref <= (acc_Ir + mixer_I_ref) >>> ACCUM_SHIFT;
                    result_Q_ref <= (acc_Qr + mixer_Q_ref) >>> ACCUM_SHIFT;
                    new_data <= 1'b1;
                    acc_IA <= {ACCUM_W{1'b0}};  acc_QA <= {ACCUM_W{1'b0}};
                    acc_Ir <= {ACCUM_W{1'b0}};  acc_Qr <= {ACCUM_W{1'b0}};
                    cnt    <= 16'd0;
                end else begin
                    acc_IA <= acc_IA + mixer_I_A;
                    acc_QA <= acc_QA + mixer_Q_A;
                    acc_Ir <= acc_Ir + mixer_I_ref;
                    acc_Qr <= acc_Qr + mixer_Q_ref;
                    cnt    <= cnt + 1'b1;
                end
            end
        end
    end

endmodule
