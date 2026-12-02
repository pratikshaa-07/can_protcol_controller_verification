// Receive FIFO, gray pointer async FIFO. Write side can_clk, read side pclk.

// The read is a continuous combinational window on the head entry, since
// software reads it as four APB words in any order. rd_en is the release
// (CMD.RXB_RELEASE) and only advances the pointer. Storage is a register
// array, 4 x 128 is too small for a RAM anyway.

`default_nettype none

module can_afifo #(
    parameter integer MSG_W = 128,
    parameter integer RX_FIFO_DEPTH = 4   // power of two, >= 2
) (
    // write side, can_clk
    input wire wr_clk,
    input wire wr_rst_n,
    input wire wr_en,// from can_acf, already gated
    input wire [MSG_W-1:0] wr_data,
    output wire wr_full,

    // read side, pclk
    input wire rd_clk,
    input wire rd_rst_n,
    input wire rd_en,// release pulse
    output wire [MSG_W-1:0] rd_data,   // head entry

    output wire rd_nempty, // SR.RXNEMP
    output wire rd_full // SR.RXFULL
);

    // pointers are one bit wider than the address, that bit tells full
    // from empty
    localparam integer RX_FIFO_AW = $clog2(RX_FIFO_DEPTH);

    // full when the top two gray bits are inverted and the rest match.
    // 3 << (AW-1) sets exactly the top two bits for any AW >= 1.
    localparam [RX_FIFO_AW:0] FULL_XOR = (3 << (RX_FIFO_AW - 1));

    // unreset, every entry is written whole before it can be read
    reg [MSG_W-1:0] rx_fifo_mem [0:RX_FIFO_DEPTH-1];

    // write side. Binary for addressing, gray for the crossing, both flops.
    reg [RX_FIFO_AW:0] wr_bin;
    reg [RX_FIFO_AW:0] wr_gray_reg;

    reg [RX_FIFO_AW:0] rd_gray_meta_reg;
    reg [RX_FIFO_AW:0] rd_gray_sync_reg;

    // read side pointer, declared here because the sync chain samples it
    reg [RX_FIFO_AW:0] rd_gray_reg;

    wire wr_fire = wr_en & ~wr_full;
    wire [RX_FIFO_AW:0] wr_bin_next = wr_bin + {{RX_FIFO_AW{1'b0}}, wr_fire};
    wire [RX_FIFO_AW:0] wr_gray_next = wr_bin_next ^ (wr_bin_next >> 1);

    // computed on the next pointer so it is right the cycle after the
    // write that filled the FIFO
    wire full_next = (wr_gray_next == (rd_gray_sync_reg ^ FULL_XOR));

    reg wr_full_reg;

    always @(posedge wr_clk or negedge wr_rst_n) begin
        if (!wr_rst_n) begin
            wr_bin <= {(RX_FIFO_AW+1){1'b0}};
            wr_gray_reg <= {(RX_FIFO_AW+1){1'b0}};
            wr_full_reg <= 1'b0;
        end
        else begin
            wr_bin <= wr_bin_next;
            wr_gray_reg <= wr_gray_next;
            wr_full_reg <= full_next;
        end
    end

    always @(posedge wr_clk) begin
        if (wr_fire) begin
            rx_fifo_mem[wr_bin[RX_FIFO_AW-1:0]] <= wr_data;
        end
    end

    // read pointer into the write domain. A sample taken mid change is
    // still a valid older pointer, so the FIFO only ever looks emptier.
    always @(posedge wr_clk or negedge wr_rst_n) begin
        if (!wr_rst_n) begin
            rd_gray_meta_reg <= {(RX_FIFO_AW+1){1'b0}};
            rd_gray_sync_reg <= {(RX_FIFO_AW+1){1'b0}};
        end
        else begin
            rd_gray_meta_reg <= rd_gray_reg;
            rd_gray_sync_reg <= rd_gray_meta_reg;
        end
    end

    // read side, reset by its own side's reset
    reg [RX_FIFO_AW:0] rd_bin;

    reg [RX_FIFO_AW:0] wr_gray_meta_reg;
    reg [RX_FIFO_AW:0] wr_gray_sync_reg;

    reg rd_empty_reg;
    reg rd_full_reg;

    wire rd_fire = rd_en & ~rd_empty_reg;
    wire [RX_FIFO_AW:0] rd_bin_next = rd_bin + {{RX_FIFO_AW{1'b0}}, rd_fire};
    wire [RX_FIFO_AW:0] rd_gray_next = rd_bin_next ^ (rd_bin_next >> 1);

    wire empty_next = (rd_gray_next == wr_gray_sync_reg);

    // full as seen from the read side, for SR.RXFULL. Conservative, it can
    // say full a little longer than true but never shows space that is
    // not there.
    wire full_rd_next = (wr_gray_sync_reg == (rd_gray_next ^ FULL_XOR));

    always @(posedge rd_clk or negedge rd_rst_n) begin
        if (!rd_rst_n) begin
            rd_bin <= {(RX_FIFO_AW+1){1'b0}};
            rd_gray_reg <= {(RX_FIFO_AW+1){1'b0}};
            rd_empty_reg <= 1'b1;
            rd_full_reg <= 1'b0;
        end
        else begin
            rd_bin <= rd_bin_next;
            rd_gray_reg <= rd_gray_next;
            rd_empty_reg <= empty_next;
            rd_full_reg <= full_rd_next;
        end
    end

    always @(posedge rd_clk or negedge rd_rst_n) begin
        if (!rd_rst_n) begin
            wr_gray_meta_reg <= {(RX_FIFO_AW+1){1'b0}};
            wr_gray_sync_reg <= {(RX_FIFO_AW+1){1'b0}};
        end
        else begin
            wr_gray_meta_reg <= wr_gray_reg;
            wr_gray_sync_reg <= wr_gray_meta_reg;
        end
    end

    // while empty rd_data shows whatever the next slot held last,
    // can_regfile masks that to zero
    assign rd_data = rx_fifo_mem[rd_bin[RX_FIFO_AW-1:0]];
    assign rd_nempty = ~rd_empty_reg;
    assign rd_full = rd_full_reg;
    assign wr_full = wr_full_reg;

endmodule

`default_nettype wire
