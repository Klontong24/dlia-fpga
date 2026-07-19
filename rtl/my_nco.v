// my_nco.v - Pipelined quarter-wave NCO (sin/cos) with a 32-bit phase accumulator.
module my_nco #(
    parameter integer PHASE_W   = 32,
    parameter integer OUT_W     = 16,
    parameter integer TBL_W     = 8,
    parameter         DITHER_EN = 1
)(
    input  wire                    clk,
    input  wire                    reset_n,
    input  wire                    clken,
    input  wire [PHASE_W-1:0]      phi_inc_i,

    output reg  signed [OUT_W-1:0] fsin_o,
    output reg  signed [OUT_W-1:0] fcos_o,
    output reg                     out_valid
);

    localparam integer        TRUNC_W = PHASE_W - 2 - TBL_W;
    localparam [OUT_W-1:0]     MAXVAL  = {1'b0, {(OUT_W-1){1'b1}}};

    (* romstyle = "M10K" *) reg signed [OUT_W-1:0] tbl [0:(1<<TBL_W)-1];
    initial begin
        $readmemh("nco_lut.hex", tbl);
    end

    reg [PHASE_W-1:0] phase_acc;
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n)            phase_acc <= {PHASE_W{1'b0}};
        else if (clken)          phase_acc <= phase_acc + phi_inc_i;
    end

    reg [31:0] lfsr;
    wire lfsr_fb = lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0];
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n)            lfsr <= 32'hACE1_2345;
        else if (clken)          lfsr <= {lfsr[30:0], lfsr_fb};
    end

    wire [PHASE_W-1:0] dith_ext =
        (DITHER_EN != 0) ? { {(PHASE_W-TRUNC_W){1'b0}}, lfsr[TRUNC_W-1:0] }
                         : {PHASE_W{1'b0}};
    wire [PHASE_W-1:0] phase_lut = phase_acc + dith_ext;

    wire [1:0]       quad = phase_lut[PHASE_W-1:PHASE_W-2];
    wire [TBL_W-1:0] idx  = phase_lut[PHASE_W-3:PHASE_W-2-TBL_W];

    wire [TBL_W-1:0] idx_mir = (~idx) + 1'b1;
    wire             mir_sat = (idx == {TBL_W{1'b0}});

    reg [TBL_W-1:0] addr_sin_s1, addr_cos_s1;
    reg             sat_sin_s1,  sat_cos_s1;
    reg             neg_sin_s1,  neg_cos_s1;
    reg             valid_s1;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            addr_sin_s1 <= {TBL_W{1'b0}}; addr_cos_s1 <= {TBL_W{1'b0}};
            sat_sin_s1  <= 1'b0;          sat_cos_s1  <= 1'b0;
            neg_sin_s1  <= 1'b0;          neg_cos_s1  <= 1'b0;
            valid_s1    <= 1'b0;
        end else begin
            valid_s1 <= clken;
            case (quad)
                2'b00: begin
                    addr_sin_s1 <= idx;     sat_sin_s1 <= 1'b0;
                    addr_cos_s1 <= idx_mir; sat_cos_s1 <= mir_sat;
                    neg_sin_s1  <= 1'b0;    neg_cos_s1 <= 1'b0;
                end
                2'b01: begin
                    addr_sin_s1 <= idx_mir; sat_sin_s1 <= mir_sat;
                    addr_cos_s1 <= idx;     sat_cos_s1 <= 1'b0;
                    neg_sin_s1  <= 1'b0;    neg_cos_s1 <= 1'b1;
                end
                2'b10: begin
                    addr_sin_s1 <= idx;     sat_sin_s1 <= 1'b0;
                    addr_cos_s1 <= idx_mir; sat_cos_s1 <= mir_sat;
                    neg_sin_s1  <= 1'b1;    neg_cos_s1 <= 1'b1;
                end
                2'b11: begin
                    addr_sin_s1 <= idx_mir; sat_sin_s1 <= mir_sat;
                    addr_cos_s1 <= idx;     sat_cos_s1 <= 1'b0;
                    neg_sin_s1  <= 1'b1;    neg_cos_s1 <= 1'b0;
                end
            endcase
        end
    end

    reg signed [OUT_W-1:0] sin_rom_s2, cos_rom_s2;
    reg                    neg_sin_s2, neg_cos_s2;
    reg                    valid_s2;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            sin_rom_s2 <= {OUT_W{1'b0}}; cos_rom_s2 <= {OUT_W{1'b0}};
            neg_sin_s2 <= 1'b0;          neg_cos_s2 <= 1'b0;
            valid_s2   <= 1'b0;
        end else begin
            sin_rom_s2 <= sat_sin_s1 ? MAXVAL : tbl[addr_sin_s1];
            cos_rom_s2 <= sat_cos_s1 ? MAXVAL : tbl[addr_cos_s1];
            neg_sin_s2 <= neg_sin_s1; neg_cos_s2 <= neg_cos_s1;
            valid_s2   <= valid_s1;
        end
    end

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            fsin_o <= {OUT_W{1'b0}}; fcos_o <= {OUT_W{1'b0}}; out_valid <= 1'b0;
        end else begin
            fsin_o    <= neg_sin_s2 ? -sin_rom_s2 : sin_rom_s2;
            fcos_o    <= neg_cos_s2 ? -cos_rom_s2 : cos_rom_s2;
            out_valid <= valid_s2;
        end
    end

endmodule
