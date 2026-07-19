// cordic_iq.v - Pipelined CORDIC in vectoring mode: magnitude and phase (Q1.31) from an IQ pair.
module cordic_iq #(
    parameter STAGES = 16,
    parameter WIDTH  = 32
)(
    input  wire                    clk,
    input  wire                    rst_n,
    input  wire                    valid_in,
    input  wire signed [WIDTH-1:0] i_in,
    input  wire signed [WIDTH-1:0] q_in,
    output reg                     valid_out,
    output reg        [WIDTH-1:0]  magnitude,
    output reg signed [WIDTH-1:0]  phase
);

function [WIDTH-1:0] atan_lut;
    input integer idx;
    case (idx)
        0:  atan_lut = 32'h20000000;
        1:  atan_lut = 32'h12E4051E;
        2:  atan_lut = 32'h09FB385B;
        3:  atan_lut = 32'h05111D35;
        4:  atan_lut = 32'h028B0D43;
        5:  atan_lut = 32'h0145D7E1;
        6:  atan_lut = 32'h00A2F61E;
        7:  atan_lut = 32'h00517C55;
        8:  atan_lut = 32'h0028BE53;
        9:  atan_lut = 32'h00145F2E;
        10: atan_lut = 32'h000A2F98;
        11: atan_lut = 32'h000517CC;
        12: atan_lut = 32'h00028BE6;
        13: atan_lut = 32'h000145F3;
        14: atan_lut = 32'h0000A2FA;
        15: atan_lut = 32'h0000517D;
        default: atan_lut = 32'h0;
    endcase
endfunction

reg signed [WIDTH-1:0] x_p [0:STAGES];
reg signed [WIDTH-1:0] y_p [0:STAGES];
reg signed [WIDTH-1:0] z_p [0:STAGES];
reg                    v_p [0:STAGES];

always @(posedge clk) begin
    if (!rst_n) begin
        x_p[0] <= {WIDTH{1'b0}};
        y_p[0] <= {WIDTH{1'b0}};
        z_p[0] <= {WIDTH{1'b0}};
        v_p[0] <= 1'b0;
    end else begin
        v_p[0] <= valid_in;
        if (i_in[WIDTH-1]) begin
            x_p[0] <= -i_in;
            y_p[0] <= -q_in;
            z_p[0] <= q_in[WIDTH-1] ? {1'b1, {(WIDTH-1){1'b0}}}
                                     : {1'b0, {(WIDTH-1){1'b1}}};
        end else begin
            x_p[0] <= i_in;
            y_p[0] <= q_in;
            z_p[0] <= {WIDTH{1'b0}};
        end
    end
end

genvar s;
generate
    for (s = 0; s < STAGES; s = s + 1) begin : stage
        wire                    d   = y_p[s][WIDTH-1];
        wire signed [WIDTH-1:0] ysh = $signed(y_p[s]) >>> s;
        wire signed [WIDTH-1:0] xsh = $signed(x_p[s]) >>> s;
        wire signed [WIDTH-1:0] lut = $signed(atan_lut(s));

        always @(posedge clk) begin
            if (!rst_n) begin
                x_p[s+1] <= {WIDTH{1'b0}};
                y_p[s+1] <= {WIDTH{1'b0}};
                z_p[s+1] <= {WIDTH{1'b0}};
                v_p[s+1] <= 1'b0;
            end else begin
                v_p[s+1] <= v_p[s];
                if (!d) begin
                    x_p[s+1] <= x_p[s] + ysh;
                    y_p[s+1] <= y_p[s] - xsh;
                    z_p[s+1] <= z_p[s] + lut;
                end else begin
                    x_p[s+1] <= x_p[s] - ysh;
                    y_p[s+1] <= y_p[s] + xsh;
                    z_p[s+1] <= z_p[s] - lut;
                end
            end
        end
    end
endgenerate

always @(posedge clk) begin
    if (!rst_n) begin
        valid_out <= 1'b0;
        magnitude <= {WIDTH{1'b0}};
        phase     <= {WIDTH{1'b0}};
    end else begin
        valid_out <= v_p[STAGES];
        magnitude <= x_p[STAGES];
        phase     <= z_p[STAGES];
    end
end

endmodule
