// Acceptance filter, purely combinational. rx_message is stable at rx_valid so there is nothing to latch.
// Mask bit 1 = must match, 0 = don't care, so an all zero mask accepts everything.

`default_nettype none

module can_acf #(
    parameter integer APB_DATA_W = 32,
    parameter integer NUM_FILTERS = 2
) (
    input wire [APB_DATA_W-1:0] rx_id,   // word 0 of rx_message
    input wire rx_valid,
    input wire fifo_full,
    input wire bus_off,

    // filter n is bits [n*32 +: 32] of afmr/afir and bit n of uaf
    input wire [NUM_FILTERS*APB_DATA_W-1:0] afmr,
    input wire [NUM_FILTERS*APB_DATA_W-1:0] afir,
    input wire [NUM_FILTERS-1:0] uaf,

    output wire fifo_wr,
    output wire rx_overflow   // ISR.RXOFLW
);

    // every bit the mask cares about must be equal. The whole word is
    // compared so IDE and RTR are filtered along with the id.
    wire [NUM_FILTERS-1:0] match;

    genvar i;
    generate
        for (i = 0; i < NUM_FILTERS; i = i + 1) begin : g_filter
            assign match[i] = (((rx_id ^ afir[i*APB_DATA_W +: APB_DATA_W]) & afmr[i*APB_DATA_W +: APB_DATA_W]) == {APB_DATA_W{1'b0}});
        end
    endgenerate

    // bus off stores nothing new (what is already in the FIFO stays).
    // No enabled filters means accept all. Filters are ORed.
    wire any_enabled = |uaf;
    wire accept = ~bus_off & (~any_enabled | (|(uaf & match)));

    // overflow only counts accepted frames, a rejected one lost nothing.
    // The ack is not gated by the filter, that stays in can_bsp.
    assign fifo_wr = rx_valid & accept & ~fifo_full;
    assign rx_overflow = rx_valid & accept & fifo_full;

endmodule
