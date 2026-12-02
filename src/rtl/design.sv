// CAN 2.0B controller with APB4 slave interface. Wiring only, no logic,
// so that every module below can be timed as a single clock design.
// PRESETn is the only external reset, both domains synchronise it.


//  pclk: can_apb_slave, can_regfile, can_irq, FIFO read side
//  can_clk: can_core and everything under it, FIFO write side
//  both: can_cdc_p2c, can_cdc_c2p, can_afifo

`include "can_stuff.v"
`include "can_rst_sync.v"
`include "can_regfile.v"
`include "can_irq.v"
`include "can_eml.v"
`include "can_crc.v"
`include "can_core.v"
`include "can_cdc_p2c.v"
`include "can_cdc_c2p.v"
`include "can_btl.v"
`include "can_bsp.v"
`include "can_apb_slave.v"
`include "can_afifo.v"
`include "can_acf.v"

`default_nettype none

module can_top #(
    parameter integer APB_DATA_W = 32,
    parameter integer APB_ADDR_W = 8,
    parameter integer MSG_W = 128,
    parameter integer RX_FIFO_DEPTH = 4,
    parameter integer NUM_FILTERS = 2,
    parameter integer SYNC_STAGES = 2,
    parameter [7:0] BUSOFF_RUNS = 8'd128
) (
    input wire PCLK,
    input wire PRESETn,
    input wire [APB_ADDR_W-1:0] PADDR,
    input wire [2:0] PPROT,
    input wire PSEL,
    input wire PENABLE,
    input wire PWRITE,
    input wire [APB_DATA_W-1:0] PWDATA,
    input wire [APB_DATA_W/8-1:0] PSTRB,
    output wire [APB_DATA_W-1:0] PRDATA,
    output wire PREADY,
    output wire PSLVERR,

    output wire irq, // level, pclk

    input wire can_clk, // 32 MHz nominal
    input wire can_rx, // async
    output wire can_tx
);

    // reset synchronisers
    wire presetn_i;
    wire can_rst_n_i;

    can_rst_sync u_can_rst_sync_p (
        .clk(PCLK),
        .arst_n(PRESETn),
        .rst_n(presetn_i)
    );

    can_rst_sync u_can_rst_sync_c (
        .clk(can_clk),
        .arst_n(PRESETn),
        .rst_n(can_rst_n_i)
    );

    // apb slave <-> regfile
    wire [APB_ADDR_W-3:0] reg_addr;
    wire reg_wr_en;
    wire reg_rd_en;
    wire [APB_DATA_W-1:0] reg_wdata;
    wire [APB_DATA_W/8-1:0] reg_strb;
    wire [APB_DATA_W-1:0] reg_rdata;
    wire reg_addr_unmapped;
    wire reg_gated_blocked;
    wire reg_brp_zero_blocked;

    // regfile <-> irq
    wire isr_wr_en;
    wire ier_wr_en;
    wire [7:0] isr_q;
    wire [7:0] ier_q;
    wire rxuflw_set;
    wire srst;

    // config, pclk side
    wire init_mode;
    wire [5:0] cfg_brp;
    wire [3:0] cfg_tseg1;
    wire [2:0] cfg_tseg2;
    wire [1:0] cfg_sjw;
    wire cfg_sam;
    wire cfg_listen_only;
    wire cfg_loopback;
    wire cfg_single_shot;
    wire [NUM_FILTERS-1:0] cfg_uaf;
    wire [NUM_FILTERS*APB_DATA_W-1:0] cfg_afmr;
    wire [NUM_FILTERS*APB_DATA_W-1:0] cfg_afir;

    // tx path, pclk side
    wire [MSG_W-1:0] tx_msg;
    wire tx_request_p;
    wire tx_abort_p;

    // config, can_clk side
    wire cfg_valid_c;
    wire [5:0] brp_c;
    wire [3:0] tseg1_c;
    wire [2:0] tseg2_c;
    wire [1:0] sjw_c;
    wire sam_c;
    wire listen_only_c;
    wire loopback_c;
    wire single_shot_c;
    wire [NUM_FILTERS-1:0] uaf_c;
    wire [NUM_FILTERS*APB_DATA_W-1:0] afmr_c;
    wire [NUM_FILTERS*APB_DATA_W-1:0] afir_c;

    // tx path, can_clk side
    wire [MSG_W-1:0] tx_message_c;
    wire tx_request_c;
    wire tx_abort_c;

    wire rx_sync_c;

    // FIFO write side
    wire [MSG_W-1:0] rx_message_c;
    wire fifo_wr_c;
    wire fifo_full_c;

    // FIFO read side
    wire [MSG_W-1:0] rx_msg_p;
    wire rx_fifo_nempty_p;
    wire rx_fifo_full_p;
    wire rxb_release_p;

    // status and events, can_clk side
    wire sample_point_c;
    wire [8:0] tec_c;
    wire [7:0] rec_c;
    wire [1:0] err_state_c;
    wire err_warn_c;
    wire on_bus_c;
    wire is_transmitter_c;
    wire bus_idle_c;
    wire tx_pend_c;
    wire [4:0] err_type_c;
    wire tx_done_c;
    wire err_valid_c;
    wire irq_bus_off_c;
    wire arb_lost_c;
    wire rx_overflow_c;

    // status and events, pclk side
    wire [8:0] sts_tec;
    wire [7:0] sts_rec;
    wire [1:0] sts_estat;
    wire sts_errwrn;
    wire sts_onbus;
    wire sts_txbusy;
    wire sts_rxbusy;
    wire sts_bidle;
    wire sts_txbfull;
    wire set_txok;
    wire set_rxok;
    wire set_error;
    wire set_bsoff;
    wire set_arblst;
    wire set_rxoflw;
    wire [4:0] esr_set;

    // pclk side
    can_apb_slave #(
        .APB_DATA_W(APB_DATA_W),
        .APB_ADDR_W(APB_ADDR_W)
    ) u_can_apb_slave (
        .paddr(PADDR),
        .pprot(PPROT),
        .psel(PSEL),
        .penable(PENABLE),
        .pwrite(PWRITE),
        .pwdata(PWDATA),
        .pstrb(PSTRB),
        .prdata(PRDATA),
        .pready(PREADY),
        .pslverr(PSLVERR),
        .reg_addr(reg_addr),
        .reg_wr_en(reg_wr_en),
        .reg_rd_en(reg_rd_en),
        .reg_wdata(reg_wdata),
        .reg_strb(reg_strb),
        .reg_rdata(reg_rdata),
        .reg_addr_unmapped(reg_addr_unmapped),
        .reg_gated_blocked(reg_gated_blocked),
        .reg_brp_zero_blocked(reg_brp_zero_blocked)
    );

    can_regfile #(
        .APB_DATA_W(APB_DATA_W),
        .APB_ADDR_W(APB_ADDR_W),
        .NUM_FILTERS(NUM_FILTERS),
        .MSG_W(MSG_W)
    ) u_can_regfile (
        .pclk(PCLK),
        .presetn(presetn_i),
        .reg_addr(reg_addr),
        .reg_wr_en(reg_wr_en),
        .reg_rd_en(reg_rd_en),
        .reg_wdata(reg_wdata),
        .reg_strb(reg_strb),
        .reg_rdata(reg_rdata),
        .reg_addr_unmapped(reg_addr_unmapped),
        .reg_gated_blocked(reg_gated_blocked),
        .reg_brp_zero_blocked(reg_brp_zero_blocked),
        .isr_wr_en(isr_wr_en),
        .ier_wr_en(ier_wr_en),
        .isr_q(isr_q),
        .ier_q(ier_q),
        .rxuflw_set(rxuflw_set),
        .srst(srst),
        .init_mode(init_mode),
        .cfg_brp(cfg_brp),
        .cfg_tseg1(cfg_tseg1),
        .cfg_tseg2(cfg_tseg2),
        .cfg_sjw(cfg_sjw),
        .cfg_sam(cfg_sam),
        .cfg_listen_only(cfg_listen_only),
        .cfg_loopback(cfg_loopback),
        .cfg_single_shot(cfg_single_shot),
        .cfg_uaf(cfg_uaf),
        .cfg_afmr(cfg_afmr),
        .cfg_afir(cfg_afir),
        .tx_msg(tx_msg),
        .tx_request(tx_request_p),
        .tx_abort(tx_abort_p),
        .rxb_release(rxb_release_p),
        .rx_msg(rx_msg_p),
        .rx_fifo_nempty(rx_fifo_nempty_p),
        .rx_fifo_full(rx_fifo_full_p),
        .sts_tec(sts_tec),
        .sts_rec(sts_rec),
        .sts_estat(sts_estat),
        .sts_errwrn(sts_errwrn),
        .sts_onbus(sts_onbus),
        .sts_txbusy(sts_txbusy),
        .sts_rxbusy(sts_rxbusy),
        .sts_bidle(sts_bidle),
        .sts_txbfull(sts_txbfull),
        .esr_set(esr_set)
    );

    can_irq #(
        .APB_DATA_W(APB_DATA_W)
    ) u_can_irq (
        .pclk(PCLK),
        .presetn(presetn_i),
        .srst(srst),
        .isr_wr_en(isr_wr_en),
        .ier_wr_en(ier_wr_en),
        .wdata(reg_wdata),
        .strb(reg_strb),
        .isr_q(isr_q),
        .ier_q(ier_q),
        .set_txok(set_txok),
        .set_rxok(set_rxok),
        .set_error(set_error),
        .set_bsoff(set_bsoff),
        .set_arblst(set_arblst),
        .set_rxoflw(set_rxoflw),
        .set_rxuflw(rxuflw_set),
        .errwrn_level(sts_errwrn),   // level from the status bundle, can_irq does the edge
        .irq(irq)
    );

    // CDC
    can_cdc_p2c #(
        .APB_DATA_W(APB_DATA_W),
        .MSG_W(MSG_W),
        .NUM_FILTERS(NUM_FILTERS),
        .SYNC_STAGES(SYNC_STAGES)
    ) u_can_cdc_p2c (
        .pclk(PCLK),
        .presetn(presetn_i),
        .init_mode(init_mode),
        .cfg_brp(cfg_brp),
        .cfg_tseg1(cfg_tseg1),
        .cfg_tseg2(cfg_tseg2),
        .cfg_sjw(cfg_sjw),
        .cfg_sam(cfg_sam),
        .cfg_listen_only(cfg_listen_only),
        .cfg_loopback(cfg_loopback),
        .cfg_single_shot(cfg_single_shot),
        .cfg_uaf(cfg_uaf),
        .cfg_afmr(cfg_afmr),
        .cfg_afir(cfg_afir),
        .tx_msg(tx_msg),
        .tx_request(tx_request_p),
        .tx_abort(tx_abort_p),
        .can_clk(can_clk),
        .can_rst_n(can_rst_n_i),
        .can_rx(can_rx),
        .rx_sync(rx_sync_c),
        .cfg_valid(cfg_valid_c),
        .brp(brp_c),
        .tseg1(tseg1_c),
        .tseg2(tseg2_c),
        .sjw(sjw_c),
        .sam(sam_c), // unconnected, lint waiver
        .listen_only(listen_only_c),
        .loopback(loopback_c),
        .single_shot(single_shot_c),
        .uaf(uaf_c),
        .afmr(afmr_c),
        .afir(afir_c),
        .tx_request_c(tx_request_c),
        .tx_abort_c(tx_abort_c),
        .tx_message(tx_message_c)
    );

    can_cdc_c2p u_can_cdc_c2p (
        .can_clk(can_clk),
        .can_rst_n(can_rst_n_i),
        .sample_point(sample_point_c),
        .tec(tec_c),
        .rec(rec_c),
        .err_state(err_state_c),
        .err_warn(err_warn_c),
        .on_bus(on_bus_c),
        .tx_busy(is_transmitter_c),
        .bus_idle(bus_idle_c),
        .tx_buf_full(tx_pend_c),
        .irq_tx_ok(tx_done_c),
        .irq_rx_ok(fifo_wr_c), // RXOK is the FIFO write, not rx_valid
        .irq_error(err_valid_c),
        .irq_bus_off(irq_bus_off_c),
        .irq_arb_lost(arb_lost_c),
        .irq_rx_overflow(rx_overflow_c),
        .err_type(err_type_c),
        .pclk(PCLK),
        .presetn(presetn_i),
        .sts_tec(sts_tec),
        .sts_rec(sts_rec),
        .sts_estat(sts_estat),
        .sts_errwrn(sts_errwrn),
        .sts_onbus(sts_onbus),
        .sts_txbusy(sts_txbusy),
        .sts_rxbusy(sts_rxbusy),
        .sts_bidle(sts_bidle),
        .sts_txbfull(sts_txbfull),
        .set_txok(set_txok),
        .set_rxok(set_rxok),
        .set_error(set_error),
        .set_bsoff(set_bsoff),
        .set_arblst(set_arblst),
        .set_rxoflw(set_rxoflw),
        .esr_set(esr_set)
    );

    // receive FIFO
    can_afifo #(
        .MSG_W(MSG_W),
        .RX_FIFO_DEPTH(RX_FIFO_DEPTH)
    ) u_can_afifo (
        .wr_clk(can_clk),
        .wr_rst_n(can_rst_n_i),
        .wr_en(fifo_wr_c),
        .wr_data(rx_message_c),
        .wr_full(fifo_full_c),
        .rd_clk(PCLK),
        .rd_rst_n(presetn_i),
        .rd_en(rxb_release_p),
        .rd_data(rx_msg_p),
        .rd_nempty(rx_fifo_nempty_p),
        .rd_full(rx_fifo_full_p)
    );

    // protocol engine
    can_core #(
        .APB_DATA_W(APB_DATA_W),
        .MSG_W(MSG_W),
        .NUM_FILTERS(NUM_FILTERS),
        .BUSOFF_RUNS(BUSOFF_RUNS)
    ) u_can_core (
        .can_clk(can_clk),
        .rst_n(can_rst_n_i),
        .rx_sync(rx_sync_c),
        .can_tx(can_tx),
        .cfg_valid(cfg_valid_c),
        .brp(brp_c),
        .tseg1(tseg1_c),
        .tseg2(tseg2_c),
        .sjw(sjw_c),
        .listen_only(listen_only_c),
        .loopback(loopback_c),
        .single_shot(single_shot_c),
        .uaf(uaf_c),
        .afmr(afmr_c),
        .afir(afir_c),
        .tx_message(tx_message_c),
        .tx_request(tx_request_c),
        .tx_abort(tx_abort_c),
        .rx_message(rx_message_c),
        .fifo_wr(fifo_wr_c),
        .fifo_full(fifo_full_c),
        .sample_point(sample_point_c),
        .tec(tec_c),
        .rec(rec_c),
        .err_state(err_state_c),
        .err_warn(err_warn_c),
        .on_bus(on_bus_c),
        .is_transmitter(is_transmitter_c),
        .bus_idle(bus_idle_c),
        .tx_pend(tx_pend_c),
        .err_type(err_type_c),
        .tx_done(tx_done_c),
        .err_valid(err_valid_c),
        .irq_bus_off(irq_bus_off_c),
        .arb_lost(arb_lost_c),
        .rx_overflow(rx_overflow_c)
    );

endmodule

`default_nettype wire
