// CDC layer, can_clk to pclk. The status bundle goes over a req/ack
// handshake, the six events over toggle synchronisers, and err_type is
// captured on the error event.


// The bundle is a handshake and not per bit sync chains because TEC and
// REC can change on the same sample point by different amounts, and
// separate chains could latch a mix of old and new bits.

`default_nettype none

module can_cdc_c2p (
    // can_clk side
    input wire can_clk,
    input wire can_rst_n,

    input wire sample_point, // one exchange attempted per bit

    input wire [8:0] tec,
    input wire [7:0] rec,
    input wire [1:0] err_state,
    input wire err_warn,
    input wire on_bus,
    input wire tx_busy, // bsp is_transmitter
    input wire bus_idle,
    input wire tx_buf_full, // bsp tx_pend

    // one cycle pulses
    input wire irq_tx_ok,
    input wire irq_rx_ok,
    input wire irq_error,
    input wire irq_bus_off,
    input wire irq_arb_lost,
    input wire irq_rx_overflow,

    input wire [4:0] err_type,   // held while err_valid is low

    // pclk side
    input wire pclk,
    input wire presetn,

    output wire [8:0] sts_tec,
    output wire [7:0] sts_rec,
    output wire [1:0] sts_estat,
    output wire sts_errwrn,
    output wire sts_onbus,
    output wire sts_txbusy,
    output wire sts_rxbusy,
    output wire sts_bidle,
    output wire sts_txbfull,

    // one cycle pulses to can_irq
    output wire set_txok,
    output wire set_rxok,
    output wire set_error,
    output wire set_bsoff,
    output wire set_arblst,
    output wire set_rxoflw,

    output wire [4:0] esr_set    // one pulse per ESR bit
);

    // status bundle
    localparam integer STS_W = 25;

    // RXBUSY has no source of its own, includes interframe space
    wire rx_busy = ~bus_idle & ~tx_busy;

    // [24] onbus [23] errwrn [22] txbfull [21] bidle [20] rxbusy
    // [19] txbusy [18:17] estat [16:9] rec [8:0] tec
    wire [STS_W-1:0] status_now = {on_bus, err_warn, tx_buf_full, bus_idle, rx_busy,
                                   tx_busy, err_state, rec, tec};

    reg [STS_W-1:0] status_hold_reg;
    reg req_tog;
    reg ack_meta_reg;
    reg ack_sync_reg;

    reg req_meta_reg;
    reg req_sync_reg;
    reg [STS_W-1:0] status_cap_reg;
    reg ack_tog;

    // a new exchange only starts once the last one is acked, a sample
    // point that lands mid exchange is skipped. Nothing is lost, the next
    // exchange carries the newer value.
    always @(posedge can_clk or negedge can_rst_n) begin
        if (!can_rst_n) begin
            status_hold_reg <= {STS_W{1'b0}};
            req_tog <= 1'b0;
            ack_meta_reg <= 1'b0;
            ack_sync_reg <= 1'b0;
        end
        else begin
            ack_meta_reg <= ack_tog;
            ack_sync_reg <= ack_meta_reg;

            if (sample_point & (req_tog == ack_sync_reg)) begin
                status_hold_reg <= status_now;
                req_tog <= ~req_tog;
            end
            else begin
                status_hold_reg <= status_hold_reg;
                req_tog <= req_tog;
            end
        end
    end

    // capture when the synced request differs from the ack, then ack.
    // Reset value 0 reads as TEC 0, REC 0, error active, all flags clear.
    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            req_meta_reg <= 1'b0;
            req_sync_reg <= 1'b0;
            status_cap_reg <= {STS_W{1'b0}};
            ack_tog <= 1'b0;
        end
        else begin
            req_meta_reg <= req_tog;
            req_sync_reg <= req_meta_reg;

            if (req_sync_reg != ack_tog) begin
                status_cap_reg <= status_hold_reg;
                ack_tog <= ~ack_tog;
            end
            else begin
                status_cap_reg <= status_cap_reg;
                ack_tog <= ack_tog;
            end
        end
    end

    assign sts_tec = status_cap_reg[8:0];
    assign sts_rec = status_cap_reg[16:9];
    assign sts_estat = status_cap_reg[18:17];
    assign sts_txbusy = status_cap_reg[19];
    assign sts_rxbusy = status_cap_reg[20];
    assign sts_bidle = status_cap_reg[21];
    assign sts_txbfull = status_cap_reg[22];
    assign sts_errwrn = status_cap_reg[23];
    assign sts_onbus = status_cap_reg[24];

    // ---- event toggles ----
    // done as vectors so all six are built exactly the same way
    localparam integer NUM_EVENTS = 6;

    // 0 TXOK, 1 RXOK, 2 ERROR, 3 BSOFF, 4 ARBLST, 5 RXOFLW
    wire [NUM_EVENTS-1:0] evt_pulse_c = {irq_rx_overflow, irq_arb_lost, irq_bus_off,
                                         irq_error, irq_rx_ok, irq_tx_ok};

    reg [NUM_EVENTS-1:0] evt_tog;
    reg [NUM_EVENTS-1:0] evt_meta_reg;
    reg [NUM_EVENTS-1:0] evt_sync_reg;
    reg [NUM_EVENTS-1:0] evt_sync_q;

    always @(posedge can_clk or negedge can_rst_n) begin
        if (!can_rst_n) begin
            evt_tog <= {NUM_EVENTS{1'b0}};
        end
        else begin
            evt_tog <= evt_tog ^ evt_pulse_c;   // flip the bits that pulsed
        end
    end

    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            evt_meta_reg <= {NUM_EVENTS{1'b0}};
            evt_sync_reg <= {NUM_EVENTS{1'b0}};
            evt_sync_q <= {NUM_EVENTS{1'b0}};
        end
        else begin
            evt_meta_reg <= evt_tog;
            evt_sync_reg <= evt_meta_reg;
            evt_sync_q <= evt_sync_reg;
        end
    end

    // either edge is one event
    wire [NUM_EVENTS-1:0] evt_pulse_p = evt_sync_reg ^ evt_sync_q;

    assign set_txok = evt_pulse_p[0];
    assign set_rxok = evt_pulse_p[1];
    assign set_error = evt_pulse_p[2];
    assign set_bsoff = evt_pulse_p[3];
    assign set_arblst = evt_pulse_p[4];
    assign set_rxoflw = evt_pulse_p[5];

    // err_type capture
    // the hold is good for one bit time (two errors cannot be closer), so
    // pclk has to capture within that. This is where the 4 MHz minimum
    // pclk comes from.
    reg [4:0] err_hold_reg;

    always @(posedge can_clk or negedge can_rst_n) begin
        if (!can_rst_n) begin
            err_hold_reg <= 5'd0;
        end
        else if (irq_error) begin
            err_hold_reg <= err_type;
        end
        else begin
            err_hold_reg <= err_hold_reg;
        end
    end

    // captures and self clears, so esr_set is a pulse and not a level.
    // A level would re-set the sticky ESR bits right after a W1C.
    reg [4:0] err_cap_reg;

    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            err_cap_reg <= 5'd0;
        end
        else if (evt_pulse_p[2]) begin
            err_cap_reg <= err_hold_reg;
        end
        else begin
            err_cap_reg <= 5'd0;
        end
    end

    assign esr_set = err_cap_reg;

endmodule

`default_nettype wire
