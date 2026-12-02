// APB4 register file, owns the address map. can_apb_slave does the bus protocol, can_irq holds ISR and IER and gets a decoded strobe from here.
// A writable bit updates only on write_fire + address hit + byte lane strobe, plus INIT for the gated fields and wdata[bit] for W1C / W1P.
// Reset and hardware set beat all of them.

`default_nettype none

module can_regfile #(
    parameter integer APB_DATA_W = 32,
    parameter integer APB_ADDR_W = 8,   // at least 8, the map is 64 words
    parameter integer NUM_FILTERS = 2,  // room for four without moving anything
    parameter integer MSG_W = 128       // 4 * APB_DATA_W
) (
    input wire pclk,
    input wire presetn,

    // from can_apb_slave
    input wire [APB_ADDR_W-3:0] reg_addr,
    input wire reg_wr_en,
    input wire reg_rd_en,
    input wire [APB_DATA_W-1:0] reg_wdata,
    input wire [APB_DATA_W/8-1:0] reg_strb,
    output reg [APB_DATA_W-1:0] reg_rdata,
    output wire reg_addr_unmapped,
    output wire reg_gated_blocked,
    output wire reg_brp_zero_blocked,

    // can_irq
    input wire [7:0] isr_q,
    input wire [7:0] ier_q,
    output wire isr_wr_en,
    output wire ier_wr_en,
    output wire rxuflw_set,
    output wire srst,

    // config bundle, all init gated, packed in can_cdc_p2c
    output wire init_mode,
    output wire [5:0] cfg_brp,
    output wire [3:0] cfg_tseg1,
    output wire [2:0] cfg_tseg2,
    output wire [1:0] cfg_sjw,
    output wire cfg_sam,
    output wire cfg_listen_only,
    output wire cfg_loopback,
    output wire cfg_single_shot,
    output wire [NUM_FILTERS-1:0] cfg_uaf,
    output wire [NUM_FILTERS*APB_DATA_W-1:0] cfg_afmr,
    output wire [NUM_FILTERS*APB_DATA_W-1:0] cfg_afir,

    // word n of a message is bits [32n+31:32n], word 0 is the id word
    output wire [MSG_W-1:0] tx_msg,
    output wire tx_request,
    output wire tx_abort,

    // FIFO head entry, the four RXB addresses are windows onto it
    output wire rxb_release,
    input wire [MSG_W-1:0] rx_msg,
    input wire rx_fifo_nempty,
    input wire rx_fifo_full,

    // status from can_cdc_c2p
    input wire [8:0] sts_tec,
    input wire [7:0] sts_rec,
    input wire [1:0] sts_estat,
    input wire sts_errwrn,
    input wire sts_onbus,
    input wire sts_txbusy,
    input wire sts_rxbusy,
    input wire sts_bidle,
    input wire sts_txbfull,

    input wire [4:0] esr_set // set pulse per ESR bit
);

    // address map, word index = PADDR[7:2]
    localparam integer IDX_W = APB_ADDR_W - 2;
    localparam integer MAP_W = 6;
    localparam integer NBYTE = APB_DATA_W / 8;

    localparam [MAP_W-1:0] IDX_CTRL = 6'h00;      // 0x00
    localparam [MAP_W-1:0] IDX_MODE = 6'h01;      // 0x04
    localparam [MAP_W-1:0] IDX_BTR = 6'h02;       // 0x08
    localparam [MAP_W-1:0] IDX_CMD = 6'h03;       // 0x0C
    localparam [MAP_W-1:0] IDX_SR = 6'h04;        // 0x10
    localparam [MAP_W-1:0] IDX_ECR = 6'h05;       // 0x14
    localparam [MAP_W-1:0] IDX_ESR = 6'h06;       // 0x18
    localparam [MAP_W-1:0] IDX_ISR = 6'h07;       // 0x1C
    localparam [MAP_W-1:0] IDX_IER = 6'h08;       // 0x20
    localparam [MAP_W-1:0] IDX_TXB_ID = 6'h0C;    // 0x30
    localparam [MAP_W-1:0] IDX_TXB_DLC = 6'h0D;   // 0x34
    localparam [MAP_W-1:0] IDX_TXB_DW1 = 6'h0E;   // 0x38
    localparam [MAP_W-1:0] IDX_TXB_DW2 = 6'h0F;   // 0x3C
    localparam [MAP_W-1:0] IDX_RXB_ID = 6'h10;    // 0x40
    localparam [MAP_W-1:0] IDX_RXB_DLC = 6'h11;   // 0x44
    localparam [MAP_W-1:0] IDX_RXB_DW1 = 6'h12;   // 0x48
    localparam [MAP_W-1:0] IDX_RXB_DW2 = 6'h13;   // 0x4C
    localparam [MAP_W-1:0] IDX_AFR = 6'h14;       // 0x50
    localparam [MAP_W-1:0] IDX_AFMR0 = 6'h15;     // 0x54, pairs run upward

    // BTR resets to 1 Mbit/s at 32 MHz, 16 tq, 87.5% sample point.
    // Programmed values are one less than functional. Reads 0x00001C41.
    localparam [5:0] BTR_BRP_RST = 6'd1;
    localparam [1:0] BTR_SJW_RST = 2'd1;
    localparam [3:0] BTR_TSEG1_RST = 4'd12;
    localparam [2:0] BTR_TSEG2_RST = 3'd1;
    localparam BTR_SAM_RST = 1'b0;

    // storage
    reg ctrl_init_q;                             // 0x00 [0]
    reg [2:0] mode_q;                            // 0x04 [2:0], gated
    reg [5:0] btr_brp_q;                         // 0x08 [5:0]
    reg [1:0] btr_sjw_q;                         // 0x08 [7:6]
    reg [3:0] btr_tseg1_q;                       // 0x08 [11:8]
    reg [2:0] btr_tseg2_q;                       // 0x08 [14:12]
    reg btr_sam_q;                               // 0x08 [15]
    reg [4:0] esr_q;                             // 0x18 [4:0], W1C
    reg [APB_DATA_W-1:0] txb_id_q;               // 0x30
    reg [3:0] txb_dlc_q;                         // 0x34 [31:28]
    reg [APB_DATA_W-1:0] txb_dw1_q;              // 0x38
    reg [APB_DATA_W-1:0] txb_dw2_q;              // 0x3C
    reg [NUM_FILTERS-1:0] afr_uaf_q;             // 0x50, gated
    reg [APB_DATA_W-1:0] afmr_q [0:NUM_FILTERS-1];   // 0x54, 0x5C, gated
    reg [APB_DATA_W-1:0] afir_q [0:NUM_FILTERS-1];   // 0x58, 0x60, gated

    integer li;
    integer ei;

    wire [APB_DATA_W-1:0] filter_rdata_chain [0:NUM_FILTERS];
    wire [APB_DATA_W-1:0] filter_rdata;

    // decode
    wire [MAP_W-1:0] idx;
    wire hi_zero;

    assign idx = reg_addr[MAP_W-1:0];

    // address bits above the map are unmapped, constant at APB_ADDR_W = 8
    generate
        if (IDX_W > MAP_W) begin : g_hi_addr
            assign hi_zero = ~(|reg_addr[IDX_W-1:MAP_W]);
        end
        else begin : g_no_hi_addr
            assign hi_zero = 1'b1;
        end
    endgenerate

    wire sel_ctrl = hi_zero & (idx == IDX_CTRL);
    wire sel_mode = hi_zero & (idx == IDX_MODE);
    wire sel_btr = hi_zero & (idx == IDX_BTR);
    wire sel_cmd = hi_zero & (idx == IDX_CMD);
    wire sel_sr = hi_zero & (idx == IDX_SR);
    wire sel_ecr = hi_zero & (idx == IDX_ECR);
    wire sel_esr = hi_zero & (idx == IDX_ESR);
    wire sel_isr = hi_zero & (idx == IDX_ISR);
    wire sel_ier = hi_zero & (idx == IDX_IER);
    wire sel_txb_id = hi_zero & (idx == IDX_TXB_ID);
    wire sel_txb_dlc = hi_zero & (idx == IDX_TXB_DLC);
    wire sel_txb_dw1 = hi_zero & (idx == IDX_TXB_DW1);
    wire sel_txb_dw2 = hi_zero & (idx == IDX_TXB_DW2);
    wire sel_rxb_id = hi_zero & (idx == IDX_RXB_ID);
    wire sel_rxb_dlc = hi_zero & (idx == IDX_RXB_DLC);
    wire sel_rxb_dw1 = hi_zero & (idx == IDX_RXB_DW1);
    wire sel_rxb_dw2 = hi_zero & (idx == IDX_RXB_DW2);
    wire sel_afr = hi_zero & (idx == IDX_AFR);

    wire [NUM_FILTERS-1:0] sel_afmr;
    wire [NUM_FILTERS-1:0] sel_afir;

    wire sel_rxb_any = sel_rxb_id | sel_rxb_dlc | sel_rxb_dw1 | sel_rxb_dw2;

    wire mapped = sel_ctrl | sel_mode | sel_btr | sel_cmd | sel_sr | sel_ecr | sel_esr |
                  sel_isr | sel_ier | sel_txb_id | sel_txb_dlc | sel_txb_dw1 | sel_txb_dw2 |
                  sel_rxb_any | sel_afr | (|sel_afmr) | (|sel_afir);

    assign reg_addr_unmapped = ~mapped;

    // write enables
    // lane_wr_gated is the only enable a config flop sees. The can_clk
    // side captures on ~INIT, so the two windows never overlap.
    wire [NBYTE-1:0] lane_wr;
    wire [NBYTE-1:0] lane_wr_gated;

    assign lane_wr = {NBYTE{reg_wr_en}} & reg_strb;
    assign lane_wr_gated = lane_wr & {NBYTE{ctrl_init_q}};

    wire sel_gated = sel_mode | sel_btr | sel_afr | (|sel_afmr) | (|sel_afir);

    // a write with no strobes changes nothing, so it is not an error
    assign reg_gated_blocked = reg_wr_en & sel_gated & ~ctrl_init_q & (|reg_strb);

    // BTR write that would leave BRP at 0. Functional BRP is field + 1 and
    // the bsp needs two can_clk cycles per quantum, so 0 is not usable.
    // Checked on the post strobe value: a byte write to lane 1 only does
    // not touch BRP and must not be rejected. The write is blocked.
    wire [5:0] btr_brp_next = (sel_btr & lane_wr_gated[0]) ? reg_wdata[5:0] : btr_brp_q;
    wire btr_brp_zero_write = reg_wr_en & sel_btr & ctrl_init_q & lane_wr_gated[0] & (btr_brp_next == 6'd0);

    assign reg_brp_zero_blocked = btr_brp_zero_write;

    // 0x00 CTRL
    // not gated. SRST is W1P, restores the whole map including INIT -> 1,
    // decoded combinationally so it lands on the same edge and beats the
    // INIT bit written in the same transfer.
    wire ctrl_wr_l0 = sel_ctrl & lane_wr[0];

    assign srst = ctrl_wr_l0 & reg_wdata[1];

    // ESR clears when INIT is cleared, not set, so the post mortem is
    // readable while stopped
    wire init_clear = ctrl_wr_l0 & ~reg_wdata[0] & ~srst;
    wire init_falling = ctrl_init_q & init_clear;

    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            ctrl_init_q <= 1'b1;   // the only non zero reset value
        end
        else if (srst) begin
            ctrl_init_q <= 1'b1;
        end
        else if (ctrl_wr_l0) begin
            ctrl_init_q <= reg_wdata[0];
        end
        else begin
            ctrl_init_q <= ctrl_init_q;
        end
    end

    assign init_mode = ctrl_init_q;

    // 0x04 MODE
    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            mode_q <= 3'b000;
        end
        else if (srst) begin
            mode_q <= 3'b000;
        end
        else if (sel_mode & lane_wr_gated[0]) begin
            mode_q <= reg_wdata[2:0];
        end
        else begin
            mode_q <= mode_q;
        end
    end

    assign cfg_single_shot = mode_q[2];
    assign cfg_loopback = mode_q[1];
    assign cfg_listen_only = mode_q[0];

    // 0x08 BTR
    // lane 0 = BRP + SJW, lane 1 = TSEG1 + TSEG2 + SAM. No field crosses a
    // lane so a byte write cannot tear one.
    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            btr_brp_q <= BTR_BRP_RST;
            btr_sjw_q <= BTR_SJW_RST;
            btr_tseg1_q <= BTR_TSEG1_RST;
            btr_tseg2_q <= BTR_TSEG2_RST;
            btr_sam_q <= BTR_SAM_RST;
        end
        else if (srst) begin
            btr_brp_q <= BTR_BRP_RST;
            btr_sjw_q <= BTR_SJW_RST;
            btr_tseg1_q <= BTR_TSEG1_RST;
            btr_tseg2_q <= BTR_TSEG2_RST;
            btr_sam_q <= BTR_SAM_RST;
        end
        else begin
            // whole lane blocked on a BRP zero write, not just BRP
            if (sel_btr & lane_wr_gated[0] & ~btr_brp_zero_write) begin
                btr_brp_q <= reg_wdata[5:0];
                btr_sjw_q <= reg_wdata[7:6];
            end
            else begin
                btr_brp_q <= btr_brp_q;
                btr_sjw_q <= btr_sjw_q;
            end
            if (sel_btr & lane_wr_gated[1]) begin
                btr_tseg1_q <= reg_wdata[11:8];
                btr_tseg2_q <= reg_wdata[14:12];
                btr_sam_q <= reg_wdata[15];
            end
            else begin
                btr_tseg1_q <= btr_tseg1_q;
                btr_tseg2_q <= btr_tseg2_q;
                btr_sam_q <= btr_sam_q;
            end
        end
    end

    assign cfg_brp = btr_brp_q;
    assign cfg_sjw = btr_sjw_q;
    assign cfg_tseg1 = btr_tseg1_q;
    assign cfg_tseg2 = btr_tseg2_q;
    assign cfg_sam = btr_sam_q;

    // 0x0C CMD
    // three W1P bits, no storage, reads return 0. One cycle wide because
    // write_fire is qualified on PENABLE. TX_ABORT wins over TX_REQUEST.
    wire cmd_wr_l0 = sel_cmd & lane_wr[0];

    wire rxb_release_cmd = cmd_wr_l0 & reg_wdata[2];

    assign tx_abort = cmd_wr_l0 & reg_wdata[1];
    assign tx_request = cmd_wr_l0 & reg_wdata[0] & ~reg_wdata[1];

    // release or RXB read while empty is ignored and sets RXUFLW
    assign rxb_release = rxb_release_cmd & rx_fifo_nempty;
    assign rxuflw_set = (rxb_release_cmd | (reg_rd_en & sel_rxb_any)) & ~rx_fifo_nempty;

    // 0x18 ESR
    // W1C. Priority: reset, INIT falling, hardware set, software clear.
    wire esr_clr_en = sel_esr & lane_wr[0];

    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            esr_q <= 5'b0_0000;
        end
        else if (srst) begin
            esr_q <= 5'b0_0000;
        end
        else if (init_falling) begin
            esr_q <= 5'b0_0000;
        end
        else begin
            for (ei = 0; ei < 5; ei = ei + 1) begin
                if (esr_set[ei]) begin
                    esr_q[ei] <= 1'b1;
                end
                else if (esr_clr_en & reg_wdata[ei]) begin
                    esr_q[ei] <= 1'b0;
                end
                else begin
                    esr_q[ei] <= esr_q[ei];
                end
            end
        end
    end

    // 0x1C ISR, 0x20 IER; storage is in can_irq
    assign isr_wr_en = sel_isr & reg_wr_en;
    assign ier_wr_en = sel_ier & reg_wr_en;

    // 0x30 to 0x3C TXB
    // plain RW, not gated. Writing mid transmission is harmless, the frame
    // on the wire comes from the copy captured at TX_REQUEST.
    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            txb_id_q <= {APB_DATA_W{1'b0}};
        end
        else if (srst) begin
            txb_id_q <= {APB_DATA_W{1'b0}};
        end
        else begin
            for (li = 0; li < NBYTE; li = li + 1) begin
                if (sel_txb_id & lane_wr[li]) begin
                    txb_id_q[li*8 +: 8] <= reg_wdata[li*8 +: 8];
                end
                else begin
                    txb_id_q[li*8 +: 8] <= txb_id_q[li*8 +: 8];
                end
            end
        end
    end

    // only DLC[31:28] exists
    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            txb_dlc_q <= 4'h0;
        end
        else if (srst) begin
            txb_dlc_q <= 4'h0;
        end
        else if (sel_txb_dlc & lane_wr[NBYTE-1]) begin
            txb_dlc_q <= reg_wdata[APB_DATA_W-1:APB_DATA_W-4];
        end
        else begin
            txb_dlc_q <= txb_dlc_q;
        end
    end

    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            txb_dw1_q <= {APB_DATA_W{1'b0}};
        end
        else if (srst) begin
            txb_dw1_q <= {APB_DATA_W{1'b0}};
        end
        else begin
            for (li = 0; li < NBYTE; li = li + 1) begin
                if (sel_txb_dw1 & lane_wr[li]) begin
                    txb_dw1_q[li*8 +: 8] <= reg_wdata[li*8 +: 8];
                end
                else begin
                    txb_dw1_q[li*8 +: 8] <= txb_dw1_q[li*8 +: 8];
                end
            end
        end
    end

    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            txb_dw2_q <= {APB_DATA_W{1'b0}};
        end
        else if (srst) begin
            txb_dw2_q <= {APB_DATA_W{1'b0}};
        end
        else begin
            for (li = 0; li < NBYTE; li = li + 1) begin
                if (sel_txb_dw2 & lane_wr[li]) begin
                    txb_dw2_q[li*8 +: 8] <= reg_wdata[li*8 +: 8];
                end
                else begin
                    txb_dw2_q[li*8 +: 8] <= txb_dw2_q[li*8 +: 8];
                end
            end
        end
    end

    assign tx_msg = {txb_dw2_q, txb_dw1_q, {txb_dlc_q, {(APB_DATA_W-4){1'b0}}}, txb_id_q};

    // 0x50 AFR; all zero = accept everything
    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            afr_uaf_q <= {NUM_FILTERS{1'b0}};
        end
        else if (srst) begin
            afr_uaf_q <= {NUM_FILTERS{1'b0}};
        end
        else if (sel_afr & lane_wr_gated[0]) begin
            afr_uaf_q <= reg_wdata[NUM_FILTERS-1:0];
        end
        else begin
            afr_uaf_q <= afr_uaf_q;
        end
    end

    assign cfg_uaf = afr_uaf_q;

    // 0x54 upward, AFMRn / AFIRn
    // mask then id, so each pair is two consecutive words. Mask 1 = must
    // match, which is what makes the zero reset accept everything.
    genvar gi;
    generate
        for (gi = 0; gi < NUM_FILTERS; gi = gi + 1) begin : g_filter

            localparam [MAP_W-1:0] IDX_MASK = IDX_AFMR0 + (2*gi);
            localparam [MAP_W-1:0] IDX_ID = IDX_AFMR0 + (2*gi) + 1;

            assign sel_afmr[gi] = hi_zero & (idx == IDX_MASK);
            assign sel_afir[gi] = hi_zero & (idx == IDX_ID);

            always @(posedge pclk or negedge presetn) begin : p_afmr
                integer lg;
                if (!presetn) begin
                    afmr_q[gi] <= {APB_DATA_W{1'b0}};
                end
                else if (srst) begin
                    afmr_q[gi] <= {APB_DATA_W{1'b0}};
                end
                else begin
                    for (lg = 0; lg < NBYTE; lg = lg + 1) begin
                        if (sel_afmr[gi] & lane_wr_gated[lg]) begin
                            afmr_q[gi][lg*8 +: 8] <= reg_wdata[lg*8 +: 8];
                        end
                        else begin
                            afmr_q[gi][lg*8 +: 8] <= afmr_q[gi][lg*8 +: 8];
                        end
                    end
                end
            end

            always @(posedge pclk or negedge presetn) begin : p_afir
                integer lg;
                if (!presetn) begin
                    afir_q[gi] <= {APB_DATA_W{1'b0}};
                end
                else if (srst) begin
                    afir_q[gi] <= {APB_DATA_W{1'b0}};
                end
                else begin
                    for (lg = 0; lg < NBYTE; lg = lg + 1) begin
                        if (sel_afir[gi] & lane_wr_gated[lg]) begin
                            afir_q[gi][lg*8 +: 8] <= reg_wdata[lg*8 +: 8];
                        end
                        else begin
                            afir_q[gi][lg*8 +: 8] <= afir_q[gi][lg*8 +: 8];
                        end
                    end
                end
            end

            assign cfg_afmr[gi*APB_DATA_W +: APB_DATA_W] = afmr_q[gi];
            assign cfg_afir[gi*APB_DATA_W +: APB_DATA_W] = afir_q[gi];

            // read path as an OR chain, a generated address cannot be a
            // case item in the main mux
            assign filter_rdata_chain[gi+1] = filter_rdata_chain[gi] |
                                              ({APB_DATA_W{sel_afmr[gi]}} & afmr_q[gi]) |
                                              ({APB_DATA_W{sel_afir[gi]}} & afir_q[gi]);

        end
    endgenerate

    assign filter_rdata_chain[0] = {APB_DATA_W{1'b0}};
    assign filter_rdata = filter_rdata_chain[NUM_FILTERS];

    // 0x40 to 0x4C RXB
    // read only windows onto the FIFO head, no side effects. Empty reads 0
    // and sets RXUFLW. DLC reserved bits are masked, the register behind
    // the FIFO is unreset.
    wire [APB_DATA_W-1:0] rxb_window;
    reg [APB_DATA_W-1:0] rxb_rdata;

    assign rxb_window = rx_msg[reg_addr[1:0]*APB_DATA_W +: APB_DATA_W];

    always @(*) begin
        rxb_rdata = {APB_DATA_W{1'b0}};
        if (!rx_fifo_nempty) begin
            rxb_rdata = {APB_DATA_W{1'b0}};
        end
        else if (sel_rxb_dlc) begin
            rxb_rdata = {rxb_window[APB_DATA_W-1:APB_DATA_W-4], {(APB_DATA_W-4){1'b0}}};
        end
        else begin
            rxb_rdata = rxb_window;
        end
    end

    // read mux
    // zero default, so reserved bits and unmapped addresses read 0 with
    // no storage behind them
    always @(*) begin
        reg_rdata = {APB_DATA_W{1'b0}};
        if (hi_zero) begin
            case (idx)

                IDX_CTRL: begin
                    reg_rdata[0] = ctrl_init_q;   // SRST reads 0
                end

                IDX_MODE: begin
                    reg_rdata[2:0] = mode_q;
                end

                IDX_BTR: begin
                    reg_rdata[15] = btr_sam_q;
                    reg_rdata[14:12] = btr_tseg2_q;
                    reg_rdata[11:8] = btr_tseg1_q;
                    reg_rdata[7:6] = btr_sjw_q;
                    reg_rdata[5:0] = btr_brp_q;
                end

                IDX_CMD: begin
                    reg_rdata = {APB_DATA_W{1'b0}};
                end

                IDX_SR: begin
                    reg_rdata[9] = sts_errwrn;
                    reg_rdata[8:7] = sts_estat;
                    reg_rdata[6] = rx_fifo_full;
                    reg_rdata[5] = rx_fifo_nempty;
                    reg_rdata[4] = sts_txbfull;
                    reg_rdata[3] = sts_bidle;
                    reg_rdata[2] = sts_rxbusy;
                    reg_rdata[1] = sts_txbusy;
                    reg_rdata[0] = sts_onbus;
                end

                IDX_ECR: begin
                    reg_rdata[24:16] = sts_tec;   // nine bits, can reach 263
                    reg_rdata[7:0] = sts_rec;
                end

                IDX_ESR: begin
                    reg_rdata[4:0] = esr_q;
                end

                IDX_ISR: begin
                    reg_rdata[7:0] = isr_q;
                end

                IDX_IER: begin
                    reg_rdata[7:0] = ier_q;
                end

                IDX_TXB_ID: begin
                    reg_rdata = txb_id_q;
                end

                IDX_TXB_DLC: begin
                    reg_rdata[APB_DATA_W-1:APB_DATA_W-4] = txb_dlc_q;
                end

                IDX_TXB_DW1: begin
                    reg_rdata = txb_dw1_q;
                end

                IDX_TXB_DW2: begin
                    reg_rdata = txb_dw2_q;
                end

                IDX_RXB_ID, IDX_RXB_DLC, IDX_RXB_DW1, IDX_RXB_DW2: begin
                    reg_rdata = rxb_rdata;
                end

                IDX_AFR: begin
                    reg_rdata[NUM_FILTERS-1:0] = afr_uaf_q;
                end

                default: begin
                    // filter pairs, zero for anything unmapped
                    reg_rdata = filter_rdata;
                end

            endcase
        end
        else begin
            reg_rdata = {APB_DATA_W{1'b0}};
        end
    end

endmodule
