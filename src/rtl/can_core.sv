// Protocol engine, can_clk only. Structural apart from the two loopback
// muxes, which have to sit after the can_rx synchroniser and cannot go in
// can_top.
// can_stuff and can_crc are instantiated inside can_bsp.

`default_nettype none

module can_core #(
    parameter integer APB_DATA_W = 32,
    parameter integer MSG_W = 128,
    parameter integer NUM_FILTERS = 2,
    parameter [7:0] BUSOFF_RUNS = 8'd128
) (
    input wire can_clk,
    input wire rst_n,

    input wire rx_sync, // already synchronised
    output wire can_tx,

    // config from can_cdc_p2c
    input wire cfg_valid,
    input wire [5:0] brp,
    input wire [3:0] tseg1,
    input wire [2:0] tseg2,
    input wire [1:0] sjw,
    input wire listen_only,
    input wire loopback,
    input wire single_shot,
    input wire [NUM_FILTERS-1:0] uaf,
    input wire [NUM_FILTERS*APB_DATA_W-1:0] afmr,
    input wire [NUM_FILTERS*APB_DATA_W-1:0] afir,

    input wire [MSG_W-1:0] tx_message,
    input wire tx_request,
    input wire tx_abort,

    // FIFO write side
    output wire [MSG_W-1:0] rx_message,
    output wire fifo_wr,
    input wire fifo_full,

    // status to can_cdc_c2p
    output wire sample_point,
    output wire [8:0] tec,
    output wire [7:0] rec,
    output wire [1:0] err_state,
    output wire err_warn,
    output wire on_bus,
    output wire is_transmitter,
    output wire bus_idle,
    output wire tx_pend,
    output wire [4:0] err_type,

    // interrupt events. fifo_wr doubles as the RXOK event, wired in can_top.
    output wire tx_done,
    output wire err_valid,
    output wire irq_bus_off,
    output wire arb_lost,
    output wire rx_overflow
);

    wire can_tx_int; // btl drive value before the pin force
    wire rx_source; // what the btl samples
    wire rx_bit;
    wire tx_point;
    wire tx_bit;
    wire tx_enable;
    wire sync_mode;

    wire err_active;
    wire bus_off;
    wire suspend_req;

    wire rx_valid;
    wire rx_ack_ok;
    wire in_error_flag;
    wire in_overload_flag;
    wire flag_done;
    wire [2:0] flag_bit_cnt;

    // loopback tap must be upstream of the pin force, otherwise the loop
    // sees a permanently idle bus. can_tx_int comes out of a flop so there
    // is no combinational loop. Both mux inputs are can_clk, no crossing.
    assign rx_source = loopback ? can_tx_int : rx_sync;
    assign can_tx = loopback ? 1'b1 : can_tx_int;

    can_btl u_can_btl (
        .can_clk(can_clk),
        .rst_n(rst_n),
        .rx_sync(rx_source),
        .cfg_valid(cfg_valid),
        .brp(brp),
        .tseg1(tseg1),
        .tseg2(tseg2),
        .sjw(sjw),
        .tx_bit(tx_bit),
        .tx_enable(tx_enable),
        .sync_mode(sync_mode),
        .sample_point(sample_point),
        .rx_bit(rx_bit),
        .tx_point(tx_point), // not consumed, the bsp runs on sample_point
        .can_tx(can_tx_int)
    );

    can_bsp #(
        .MSG_W(MSG_W)
    ) u_can_bsp (
        .can_clk(can_clk),
        .rst_n(rst_n),
        .cfg_valid(cfg_valid),
        .sample_point(sample_point),
        .rx_bit(rx_bit),
        .listen_only(listen_only),
        .loopback(loopback),
        .single_shot(single_shot),
        .tx_request(tx_request),
        .tx_abort(tx_abort),
        .tx_message(tx_message),
        .err_active(err_active),
        .bus_off(bus_off),
        .suspend_req(suspend_req),
        .on_bus(on_bus),
        .tx_bit(tx_bit),
        .tx_enable(tx_enable),
        .sync_mode(sync_mode),
        .rx_message(rx_message),
        .rx_valid(rx_valid),
        .tx_done(tx_done),
        .arb_lost(arb_lost),
        .err_type(err_type),
        .err_valid(err_valid),
        .is_transmitter(is_transmitter),
        .bus_idle(bus_idle),
        .tx_pend(tx_pend),
        .rx_ack_ok(rx_ack_ok),
        .in_error_flag(in_error_flag),
        .in_overload_flag(in_overload_flag),
        .flag_done(flag_done),
        .flag_bit_cnt(flag_bit_cnt)
    );

    can_eml #(
        .BUSOFF_RUNS(BUSOFF_RUNS)
    ) u_can_eml (
        .can_clk(can_clk),
        .rst_n(rst_n),
        .cfg_valid(cfg_valid),
        .sample_point(sample_point),
        .rx_bit(rx_bit),
        .err_valid(err_valid),
        .err_type(err_type),
        .is_transmitter(is_transmitter),
        .tx_done(tx_done),
        .rx_ack_ok(rx_ack_ok),
        .arb_lost(arb_lost),
        .in_error_flag(in_error_flag),
        .in_overload_flag(in_overload_flag),
        .flag_done(flag_done),
        .flag_bit_cnt(flag_bit_cnt),
        .listen_only(listen_only),
        .err_active(err_active),
        .bus_off(bus_off),
        .suspend_req(suspend_req),
        .tec(tec),
        .rec(rec),
        .err_state(err_state),
        .err_warn(err_warn),
        .on_bus(on_bus),
        .irq_bus_off(irq_bus_off)
    );

    // word 0 is the low 32 bits of rx_message
    can_acf #(
        .APB_DATA_W(APB_DATA_W),
        .NUM_FILTERS(NUM_FILTERS)
    ) u_can_acf (
        .rx_id(rx_message[APB_DATA_W-1:0]),
        .rx_valid(rx_valid),
        .fifo_full(fifo_full),
        .bus_off(bus_off),
        .afmr(afmr),
        .afir(afir),
        .uaf(uaf),
        .fifo_wr(fifo_wr),
        .rx_overflow(rx_overflow)
    );

endmodule

`default_nettype wire
