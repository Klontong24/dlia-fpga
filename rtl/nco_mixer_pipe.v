// nco_mixer_pipe.v - NCO and IQ mixer with a pipeline register stage.
module nco_mixer_pipe #(
    parameter [31:0] PHASE_INC = 32'd2863312
)(
    input  wire        clk,
    input  wire        rst_n,

    input  wire signed [13:0] DATA_A,
    input  wire signed [13:0] DATA_B,

    output reg  signed [29:0] mixer_I_A,
    output reg  signed [29:0] mixer_Q_A,
    output reg  signed [29:0] mixer_I_ref,
    output reg  signed [29:0] mixer_Q_ref,
    output reg                valid_out
);

    wire signed [15:0] nco_sin, nco_cos;
    wire               nco_valid;

    my_nco inst_nco (
        .clk       (clk),
        .reset_n   (rst_n),
        .clken     (1'b1),
        .phi_inc_i (PHASE_INC),
        .fsin_o    (nco_sin),
        .fcos_o    (nco_cos),
        .out_valid (nco_valid)
    );

    (* multstyle = "dsp" *) reg signed [29:0] s1_I_A,   s1_Q_A;
    (* multstyle = "dsp" *) reg signed [29:0] s1_I_ref, s1_Q_ref;

	 reg s1_valid;

    always @(posedge clk) begin
        if (!rst_n) begin
            s1_I_A   <= 30'sd0;
            s1_Q_A   <= 30'sd0;
            s1_I_ref <= 30'sd0;
            s1_Q_ref <= 30'sd0;
            s1_valid <= 1'b0;
        end else begin
            s1_valid <= nco_valid;
            if (nco_valid) begin
                s1_I_A   <=  DATA_A * nco_cos;
                s1_Q_A   <= -(DATA_A * nco_sin);
                s1_I_ref <=  DATA_B * nco_cos;
                s1_Q_ref <= -(DATA_B * nco_sin);
            end
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            mixer_I_A   <= 30'sd0;
            mixer_Q_A   <= 30'sd0;
            mixer_I_ref <= 30'sd0;
            mixer_Q_ref <= 30'sd0;
            valid_out   <= 1'b0;
        end else begin
            mixer_I_A   <= s1_I_A;
            mixer_Q_A   <= s1_Q_A;
            mixer_I_ref <= s1_I_ref;
            mixer_Q_ref <= s1_Q_ref;
            valid_out   <= s1_valid;
        end
    end

endmodule
