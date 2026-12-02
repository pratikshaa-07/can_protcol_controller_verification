// APB4 slave front end. Bus protocol only, holds no state so it has no clock. The address map lives in can_regfile, this block just turns its
// decode results into PSLVERR.

`default_nettype none

module can_apb_slave #(
    parameter integer APB_DATA_W = 32,
    parameter integer APB_ADDR_W = 8
) (
    // paddr[1:0] and pprot are unused, the byte lane comes from PSTRB
    input wire [APB_ADDR_W-1:0] paddr,
    input wire [2:0] pprot,
    input wire psel,
    input wire penable,
    input wire pwrite,
    input wire [APB_DATA_W-1:0] pwdata,
    input wire [APB_DATA_W/8-1:0] pstrb,
    output wire [APB_DATA_W-1:0] prdata,
    output wire pready,
    output wire pslverr,

    // register file side
    output wire [APB_ADDR_W-3:0] reg_addr,     // word index
    output wire reg_wr_en,
    output wire reg_rd_en,
    output wire [APB_DATA_W-1:0] reg_wdata,
    output wire [APB_DATA_W/8-1:0] reg_strb,
    input wire [APB_DATA_W-1:0] reg_rdata,
    input wire reg_addr_unmapped,
    input wire reg_gated_blocked,       // write to an init gated field with INIT clear
    input wire reg_brp_zero_blocked     // BTR write that would leave BRP = 0
);

    // every transfer is two cycles, nothing here can stall
    assign pready = 1'b1;

    // completion edge, writes commit here and it is one cycle wide. PSEL
    // alone is high for two cycles and would double fire a W1P bit.
    wire access_phase;

    assign access_phase = psel & penable & pready;

    assign reg_wr_en = access_phase & pwrite;
    assign reg_rd_en = access_phase & ~pwrite;

    // decode on PADDR[7:2], a misaligned access hits the containing word
    assign reg_addr = paddr[APB_ADDR_W-1:2];

    // strobes are honoured per byte lane in can_regfile
    assign reg_wdata = pwdata;
    assign reg_strb = pstrb;

    // combinational read mux, can_regfile returns 0 for unmapped addresses
    assign prdata = reg_rdata;

    // only in the last cycle of a transfer. Anything else, read only
    // register, reserved bits, partial write, completes silently.
    assign pslverr = access_phase & (reg_addr_unmapped | reg_gated_blocked | reg_brp_zero_blocked);

endmodule

`default_nettype wire
