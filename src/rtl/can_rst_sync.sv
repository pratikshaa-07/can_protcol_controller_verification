// Reset synchroniser, async assert and sync de-assert. One per clock
// domain, both fed from PRESETn.

`default_nettype none

module can_rst_sync (
    input wire clk,
    input wire arst_n,    // raw PRESETn
    output wire rst_n     // synchronised for this domain
);

    // first D tied high. arst_n low clears both flops without a clock,
    // releasing it lets the 1 walk down the chain on clk.
    reg rst_meta_reg;
    reg rst_sync_reg;

    always @(posedge clk or negedge arst_n) begin
        if (!arst_n) begin
            rst_meta_reg <= 1'b0;
            rst_sync_reg <= 1'b0;
        end
        else begin
            rst_meta_reg <= 1'b1;
            rst_sync_reg <= rst_meta_reg;
        end
    end

    assign rst_n = rst_sync_reg;

endmodule
