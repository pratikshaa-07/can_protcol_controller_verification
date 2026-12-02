// CRC-15 for the CAN frame. Accumulates during the frame, then the same
// register shifts the remainder out during the CRC field.

`default_nettype none

module can_crc (
    input wire can_clk,
    input wire rst_n,

    input wire crc_init,     // clear at frame start
    input wire crc_en,       // accumulate
    input wire crc_shift,    // shift out, feedback off
    input wire bit_valid,    // sample_point and not a stuff bit
    input wire crc_in,       // destuffed bus bit

    output wire crc_msb      // driven on tx, compared on rx
);

    // x^15 + x^14 + x^10 + x^8 + x^7 + x^4 + x^3 + 1, top term dropped
    localparam [14:0] CRC_POLY = 15'h4599;

    reg [14:0] crc_rg;
    reg [14:0] crc_rg_next;
    reg crc_fb;

    // input enters at the feedback tap so no trailing zeros are needed
    always @* begin
        crc_fb = 1'b0;
        crc_rg_next = crc_rg;

        if (crc_init) begin
            crc_rg_next = 15'h0000;
        end
        else if (bit_valid & (crc_en | crc_shift)) begin
            crc_fb = crc_en ? (crc_in ^ crc_rg[14]) : 1'b0;
            crc_rg_next = {crc_rg[13:0], 1'b0} ^ (crc_fb ? CRC_POLY : 15'h0000);
        end
        else begin
            crc_rg_next = crc_rg;
        end
    end

    always @(posedge can_clk or negedge rst_n) begin
        if (!rst_n) begin
            crc_rg <= 15'h0000;
        end
        else begin
            crc_rg <= crc_rg_next;
        end
    end

    assign crc_msb = crc_rg[14];

endmodule

`default_nettype wire
