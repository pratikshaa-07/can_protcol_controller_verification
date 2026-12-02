// CDC layer, pclk to can_clk. can_rx sync chain, config bundle held still
// by INIT, synchronised INIT as the run enable, tx_request and tx_abort as
// toggles, tx_message captured on the request pulse.
// Config goes out as named fields so can_core does not have to unpack it.

`default_nettype none

module can_cdc_p2c #(
    parameter integer APB_DATA_W = 32,
    parameter integer MSG_W = 128,
    parameter integer NUM_FILTERS = 2,
    parameter integer SYNC_STAGES = 2 // on can_rx, more stages eat the PROP_SEG budget
) (
    // pclk side
    input wire pclk,
    input wire presetn,

    input wire init_mode, // CTRL.INIT

    // all init gated in can_regfile
    input wire [5:0] cfg_brp,
    input wire [3:0] cfg_tseg1,
    input wire [2:0] cfg_tseg2,
    input wire [1:0] cfg_sjw,
    input wire cfg_sam,
    input wire cfg_listen_only,
    input wire cfg_loopback,
    input wire cfg_single_shot,
    input wire [NUM_FILTERS-1:0] cfg_uaf,
    input wire [NUM_FILTERS*APB_DATA_W-1:0] cfg_afmr,
    input wire [NUM_FILTERS*APB_DATA_W-1:0] cfg_afir,

    input wire [MSG_W-1:0] tx_msg,
    input wire tx_request, // one pclk cycle
    input wire tx_abort, // one pclk cycle

    // can_clk side
    input wire can_clk,
    input wire can_rst_n,

    input wire can_rx, // async pin

    output wire rx_sync, // recessive = 1
    output wire cfg_valid, // run enable

    output wire [5:0] brp,
    output wire [3:0] tseg1,
    output wire [2:0] tseg2,
    output wire [1:0] sjw,
    output wire sam, // no consumer, triple sampling not implemented

    output wire listen_only,
    output wire loopback,
    output wire single_shot,

    output wire [NUM_FILTERS-1:0] uaf,
    output wire [NUM_FILTERS*APB_DATA_W-1:0] afmr,
    output wire [NUM_FILTERS*APB_DATA_W-1:0] afir,

    // one can_clk cycle each
    output wire tx_request_c,
    output wire tx_abort_c,

    output wire [MSG_W-1:0] tx_message
);

    // can_rx
    // free running on can_clk, not enabled at quantum rate. Resets to 1,
    // a reset to 0 would show can_btl a dominant edge that never happened.
    reg [SYNC_STAGES-1:0] rx_meta_reg;

    always @(posedge can_clk or negedge can_rst_n) begin
        if (!can_rst_n) begin
            rx_meta_reg <= {SYNC_STAGES{1'b1}};
        end
        else begin
            rx_meta_reg <= {rx_meta_reg[SYNC_STAGES-2:0], can_rx};
        end
    end

    assign rx_sync = rx_meta_reg[SYNC_STAGES-1];

    // cfg_valid
    // The shadow captures while synchronised INIT is high, which is the
    // only time the source can move, so the two never overlap. cfg_run_reg
    // delays the run enable one more cycle so the shadow has settled
    // before anything reads it. Chain resets to 1 (INIT set).
    reg init_meta_reg;
    reg init_sync_reg;
    reg cfg_run_reg;

    wire init_sync = init_sync_reg;
    wire cfg_valid_sync = ~init_sync_reg;

    always @(posedge can_clk or negedge can_rst_n) begin
        if (!can_rst_n) begin
            init_meta_reg <= 1'b1;
            init_sync_reg <= 1'b1;
            cfg_run_reg <= 1'b0;
        end
        else begin
            init_meta_reg <= init_mode;
            init_sync_reg <= init_meta_reg;
            cfg_run_reg <= cfg_valid_sync;
        end
    end

    assign cfg_valid = cfg_run_reg;

    // cfg bundle
    // 19 = brp 6 + tseg1 4 + tseg2 3 + sjw 2 + sam 1 + 3 mode bits,
    // 65 per filter = enable + mask + id. Order only matters in this file.
    localparam integer CFG_W = 19 + NUM_FILTERS * 65;

    localparam integer CFG_BRP_LSB = 0;
    localparam integer CFG_TSEG1_LSB = CFG_BRP_LSB + 6;
    localparam integer CFG_TSEG2_LSB = CFG_TSEG1_LSB + 4;
    localparam integer CFG_SJW_LSB = CFG_TSEG2_LSB + 3;
    localparam integer CFG_SAM_LSB = CFG_SJW_LSB + 2;
    localparam integer CFG_LOM_LSB = CFG_SAM_LSB + 1;
    localparam integer CFG_LBK_LSB = CFG_LOM_LSB + 1;
    localparam integer CFG_SS_LSB = CFG_LBK_LSB + 1;
    localparam integer CFG_UAF_LSB = CFG_SS_LSB + 1;
    localparam integer CFG_AFMR_LSB = CFG_UAF_LSB + NUM_FILTERS;
    localparam integer CFG_AFIR_LSB = CFG_AFMR_LSB + NUM_FILTERS*APB_DATA_W;

    wire [CFG_W-1:0] cfg_bundle;

    assign cfg_bundle = {cfg_afir, cfg_afmr, cfg_uaf, cfg_single_shot, cfg_loopback,
                         cfg_listen_only, cfg_sam, cfg_sjw, cfg_tseg2, cfg_tseg1, cfg_brp};

    // resets to 0 rather than the register defaults, the value is never
    // used before the first capture anyway
    reg [CFG_W-1:0] cfg_hold_reg;

    always @(posedge can_clk or negedge can_rst_n) begin
        if (!can_rst_n) begin
            cfg_hold_reg <= {CFG_W{1'b0}};
        end
        else if (init_sync) begin
            cfg_hold_reg <= cfg_bundle;
        end
        else begin
            cfg_hold_reg <= cfg_hold_reg;
        end
    end

    assign brp = cfg_hold_reg[CFG_BRP_LSB +: 6];
    assign tseg1 = cfg_hold_reg[CFG_TSEG1_LSB +: 4];
    assign tseg2 = cfg_hold_reg[CFG_TSEG2_LSB +: 3];
    assign sjw = cfg_hold_reg[CFG_SJW_LSB +: 2];
    assign sam = cfg_hold_reg[CFG_SAM_LSB];
    assign listen_only = cfg_hold_reg[CFG_LOM_LSB];
    assign loopback = cfg_hold_reg[CFG_LBK_LSB];
    assign single_shot = cfg_hold_reg[CFG_SS_LSB];
    assign uaf = cfg_hold_reg[CFG_UAF_LSB +: NUM_FILTERS];
    assign afmr = cfg_hold_reg[CFG_AFMR_LSB +: NUM_FILTERS*APB_DATA_W];
    assign afir = cfg_hold_reg[CFG_AFIR_LSB +: NUM_FILTERS*APB_DATA_W];

    // tx_request, tx_abort
    // a one cycle pulse can fall between two can_clk edges, a toggle
    // cannot. Source flop toggles, two flops sync it, XOR gives the pulse.
    reg tx_req_tog;
    reg tx_abort_tog;

    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            tx_req_tog <= 1'b0;
            tx_abort_tog <= 1'b0;
        end
        else begin
            if (tx_request) begin
                tx_req_tog <= ~tx_req_tog;
            end
            else begin
                tx_req_tog <= tx_req_tog;
            end

            if (tx_abort) begin
                tx_abort_tog <= ~tx_abort_tog;
            end
            else begin
                tx_abort_tog <= tx_abort_tog;
            end
        end
    end

    reg tx_req_meta_reg;
    reg tx_req_sync_reg;
    reg tx_req_sync_q;
    reg tx_abort_meta_reg;
    reg tx_abort_sync_reg;
    reg tx_abort_sync_q;

    always @(posedge can_clk or negedge can_rst_n) begin
        if (!can_rst_n) begin
            tx_req_meta_reg <= 1'b0;
            tx_req_sync_reg <= 1'b0;
            tx_req_sync_q <= 1'b0;
            tx_abort_meta_reg <= 1'b0;
            tx_abort_sync_reg <= 1'b0;
            tx_abort_sync_q <= 1'b0;
        end
        else begin
            tx_req_meta_reg <= tx_req_tog;
            tx_req_sync_reg <= tx_req_meta_reg;
            tx_req_sync_q <= tx_req_sync_reg;
            tx_abort_meta_reg <= tx_abort_tog;
            tx_abort_sync_reg <= tx_abort_meta_reg;
            tx_abort_sync_q <= tx_abort_sync_reg;
        end
    end

    wire tx_req_pulse = tx_req_sync_reg ^ tx_req_sync_q;
    wire tx_abort_pulse = tx_abort_sync_reg ^ tx_abort_sync_q;

    assign tx_request_c = tx_req_pulse;
    assign tx_abort_c = tx_abort_pulse;

    // tx_message
    // captured on the request pulse and read positionally by the bsp for
    // the whole frame, so software rewriting TXB mid frame is harmless.
    // Unreset, written whole on the same pulse that sets tx_pend.
    reg [MSG_W-1:0] tx_hold_reg;

    always @(posedge can_clk) begin
        if (tx_req_pulse) begin
            tx_hold_reg <= tx_msg;
        end
    end

    assign tx_message = tx_hold_reg;

endmodule

`default_nettype wire
