// reset_sync.v - Reset synchronizer: asynchronous assert, synchronous deassert.
module reset_sync #(
    parameter STAGES = 2
)(
    input  wire clk,
    input  wire async_rst_n,
    output wire sync_rst_n
);

    reg [STAGES-1:0] pipe_r;

    always @(posedge clk or negedge async_rst_n) begin
        if (!async_rst_n)
            pipe_r <= {STAGES{1'b0}};
        else
            pipe_r <= {pipe_r[STAGES-2:0], 1'b1};
    end

    assign sync_rst_n = pipe_r[STAGES-1];

endmodule
