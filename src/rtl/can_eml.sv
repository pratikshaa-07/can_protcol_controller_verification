// Error management and fault confinement. TEC, REC, the active / passive /
// bus off state, bus off recovery and the eleven recessive bit detector
// for SR.ONBUS. Nothing is detected here, all errors come from can_bsp.

// Timing: the bsp registers its strobes so they land one cycle after the
// sample point. Everything here runs on sample_point_q (sample_point
// delayed) with rx_bit captured into rx_bit_q. At that instant the strobes
// and rx_bit_q describe bit N, while in_error_flag, in_overload_flag,
// flag_done, flag_bit_cnt and is_transmitter already describe bit N+1
// because they decode registers the bsp updated on bit N. The flag entry,
// flag exit and dominant run checks below rely on that.
//
// err_active, bus_off and suspend_req decode the registered state, never
// the adders, so an error that makes a node passive still sends an active
// flag.

`default_nettype none

module can_eml #(
    // 11 recessive bit runs before a bus off node comes back. Only reduce
    // in simulation. Zero never recovers, the test is run_count+1 == N.
    parameter [7:0] BUSOFF_RUNS = 8'd128
) (
    input wire can_clk,
    input wire rst_n,

    input wire cfg_valid, // only used for on_bus, does not clear the counters
    input wire sample_point,
    input wire rx_bit,

    // from can_bsp
    input wire err_valid,
    input wire [4:0] err_type, // one bit per fired condition
    input wire is_transmitter,
    input wire tx_done, // transmission done
    input wire rx_ack_ok, // reception done, judged at the ACK slot and not at rx_valid
    input wire arb_lost,
    input wire in_error_flag,
    input wire in_overload_flag,
    input wire flag_done, // six flag bits are out
    input wire [2:0] flag_bit_cnt,  // bsp bit_cnt[2:0]
    input wire listen_only, // freezes tec and rec

    // to can_bsp
    output wire err_active, // 1 active flag, 0 passive
    output wire bus_off,
    output wire suspend_req,

    output reg [8:0] tec, // up to 263, kept through bus off
    output reg [7:0] rec,
    output reg [1:0] err_state, // SR.ESTAT
    output wire err_warn, // SR.ERRWRN
    output reg on_bus, // SR.ONBUS

    output reg irq_bus_off // pulse on entering bus off
);

    localparam DOMINANT = 1'b0;
    localparam RECESSIVE = 1'b1;

    // two bits, so "bus off and active" cannot be represented
    localparam [1:0] ST_ACTIVE = 2'b00;
    localparam [1:0] ST_PASSIVE = 2'b01;
    localparam [1:0] ST_BUSOFF = 2'b10;

    // err_type bits in ESR order. Only the three tested here are named.
    localparam integer ESR_STER = 2;
    localparam integer ESR_BERR = 3;
    localparam integer ESR_ACKER = 4;

    localparam [8:0] TEC_PASSIVE = 9'd128;
    localparam [8:0] TEC_BUSOFF = 9'd256;
    localparam [7:0] REC_PASSIVE = 8'd128;

    // where REC lands after a good reception from above 127, spec allows
    // anything from 119 to 127
    localparam [7:0] REC_SNAP = 8'd127;

    localparam [8:0] TEC_WARN = 9'd96;
    localparam [7:0] REC_WARN = 8'd96;

    // rec saturates, everything above 128 behaves the same anyway
    localparam [7:0] REC_MAX = 8'd255;
    localparam [7:0] REC_SAT8 = 8'd247;   // above this +8 would wrap

    // eleventh recessive bit completes a run, runs do not overlap
    localparam [3:0] RUN_LAST = 4'd10;

    // STROBE ALIGNMENT
    reg sample_point_q;
    reg rx_bit_q;

    always @(posedge can_clk or negedge rst_n) begin
        if (!rst_n) begin
            sample_point_q <= 1'b0;
            rx_bit_q <= RECESSIVE;
        end
        else begin
            sample_point_q <= sample_point;
            if (sample_point) begin
                rx_bit_q <= rx_bit;
            end
            else begin
                rx_bit_q <= rx_bit_q;
            end
        end
    end

    // STATE
    reg [8:0] tec_next;
    reg [7:0] rec_next;
    reg [1:0] err_state_next;
    reg [3:0] recessive_run; // consecutive recessive bits
    reg [3:0] recessive_run_next;
    reg [7:0] run_count; // completed runs while bus off
    reg [7:0] run_count_next;
    reg on_bus_next;
    reg flag_prev; // in_error_flag one evaluation ago
    reg flag_prev_next;
    reg flag_active_q; // form of the flag on the wire
    reg flag_active_next;
    reg flag_done_prev;
    reg flag_done_prev_next;
    reg bit_err_charged; // bit error in a flag charged once per flag
    reg bit_err_charged_next;
    reg ack_err_pending; // ack error charge held until the flag ends
    reg ack_err_pending_next;
    reg dominant_seen;
    reg dominant_seen_next;

    // decodes of the current state. The charge conditions read these, only
    // the threshold compares use the next values.
    assign err_active = (err_state == ST_ACTIVE);
    wire err_passive = (err_state == ST_PASSIVE);
    assign bus_off = (err_state == ST_BUSOFF);

    // the flag entry and exit checks look at the error flag only, the bit
    // error and dominant run checks at both flags
    wire in_flag = in_error_flag | in_overload_flag;

    // CHARGE CONDITIONS

    // A stuff error on the bit that lost arbitration is not an error at
    // all, the recessive stuff bit was simply overwritten by a dominant one
    // from the winner. Neither counter moves.
    wire stuff_exception = err_valid & err_type[ESR_STER] & arb_lost;

    // Ack error at a passive transmitter. The +8 is held back until the
    // flag ends: if nobody drove a dominant bit during the flag the node is
    // alone on the bus and is not charged, so it cannot talk itself into
    // bus off. If a dominant was seen the charge goes through at the flag's
    // falling edge.
    wire ack_exception = err_valid & err_type[ESR_ACKER] & is_transmitter &
                         err_passive;

    // flag_prev is bit N, in_error_flag is bit N+1, so flag_rise lines
    // up with the err_valid that caused the flag
    wire flag_rise = in_error_flag & ~flag_prev;
    wire flag_fall = flag_prev & ~in_error_flag;
    wire flag_dominant = flag_prev & (rx_bit_q == DOMINANT);

    wire ack_exception_commit = flag_fall & ack_err_pending & dominant_seen;

    // Bit error while sending an active error flag or overload flag.
    // flag_prev rather than in_error_flag, otherwise the error that
    // started the flag would count as one inside it. flag_active_q rather
    // than err_active because the state may have moved on the same error.
    wire bit_err_in_flag = err_valid & err_type[ESR_BERR] &
                           ((in_error_flag & flag_prev & flag_active_q) |
                            in_overload_flag);

    // receiver detected any error, REC +1. A bit error inside its own flag
    // is charged +8 further down instead.
    wire rx_error = err_valid & ~is_transmitter & ~bit_err_in_flag &
                    ~stuff_exception;

    // receiver sent its error flag and the first bit after it is dominant,
    // so other nodes are still flagging, REC +8. flag_done rises at
    // bit_cnt 7 so rx_bit_q is the bit at 6.
    wire rx_dominant_after_flag = ~is_transmitter & in_error_flag &
                                  flag_done & ~flag_done_prev &
                                  (rx_bit_q == DOMINANT);

    // transmitter sends an error flag, TEC +8, unless one of the two
    // exceptions above applies. Keyed on the flag entry, which also covers
    // the bsp's illegal state branch.
    wire tx_sent_flag = flag_rise & is_transmitter & ~ack_exception &
                        ~stuff_exception;

    // bit error while sending an active error flag or an overload flag,
    // +8 on the counter of whichever role the node has, once per flag
    wire tx_bit_err_in_flag = bit_err_in_flag & is_transmitter &
                              ~bit_err_charged;
    wire rx_bit_err_in_flag = bit_err_in_flag & ~is_transmitter &
                              ~bit_err_charged;

    // after sending a flag the node still sees dominant bits: +8 by role
    // on the 14th consecutive one and on every 8th after that. flag_done
    // masks the hit at bit_cnt 6, and 8 divides 64 so the mod 8 test
    // survives the counter wrap.
    wire dominant_run_after_flag = in_flag & flag_done &
                                   (flag_bit_cnt == 3'b110);

    // OPERAND SELECT
    // at most one update per counter per evaluation, so one adder each. listen_only freezes the counters. In that mode the ack is never
    // driven so no reception ever counts as good and REC could only climb,
    // it would drift to 128 and stay there. on_bus and the state are not frozen.
    wire count_en = ~bus_off & ~listen_only;

    wire tec_up8 = count_en & (tx_sent_flag | tx_bit_err_in_flag |
                               ack_exception_commit |
                               (dominant_run_after_flag & is_transmitter));
    wire tec_down1 = count_en & tx_done;

    wire rec_up1 = count_en & rx_error;
    wire rec_up8 = count_en & (rx_dominant_after_flag | rx_bit_err_in_flag |
                               (dominant_run_after_flag & ~is_transmitter));
    wire rec_good = count_en & rx_ack_ok;

    // BUS OFF RECOVERY
    wire rx_recessive = (rx_bit_q == RECESSIVE);
    wire run_done = rx_recessive & (recessive_run == RUN_LAST);

    // a bus off node comes back by itself after BUSOFF_RUNS runs of eleven
    // recessive bits. Partial runs are dropped, banked runs kept.
    wire recover = bus_off & run_done & ((run_count + 8'd1) == BUSOFF_RUNS);

    // EVALUATION
    always @* begin
        tec_next = tec;
        rec_next = rec;
        err_state_next = err_state;
        recessive_run_next = recessive_run;
        run_count_next = run_count;
        flag_prev_next = flag_prev;
        flag_active_next = flag_active_q;
        flag_done_prev_next = flag_done_prev;
        bit_err_charged_next = bit_err_charged;
        ack_err_pending_next = ack_err_pending;
        dominant_seen_next = dominant_seen;

        if (sample_point_q) begin
            // counters, recover first since its clear beats any charge
            if (recover) begin
                tec_next = 9'd0;
            end
            else if (tec_up8) begin
                tec_next = tec + 9'd8;
            end
            else if (tec_down1) begin
                if (tec == 9'd0) begin
                    tec_next = 9'd0;
                end
                else begin
                    tec_next = tec - 9'd1;
                end
            end
            else begin
                tec_next = tec;
            end

            if (recover) begin
                rec_next = 8'd0;
            end
            else if (rec_up8) begin
                if (rec > REC_SAT8) begin
                    rec_next = REC_MAX;
                end
                else begin
                    rec_next = rec + 8'd8;
                end
            end
            else if (rec_up1) begin
                if (rec == REC_MAX) begin
                    rec_next = REC_MAX;
                end
                else begin
                    rec_next = rec + 8'd1;
                end
            end
            else if (rec_good) begin
                // good reception: hold at 0, drop to 127 from above it,
                // else -1
                if (rec == 8'd0) begin
                    rec_next = 8'd0;
                end
                else if (rec > REC_SNAP) begin
                    rec_next = REC_SNAP;
                end
                else begin
                    rec_next = rec - 8'd1;
                end
            end
            else begin
                rec_next = rec;
            end

            // state, compared against the next counter values. Bus off is
            // held until recover.
            if (recover) begin
                err_state_next = ST_ACTIVE;
            end
            else if (bus_off) begin
                err_state_next = ST_BUSOFF;
            end
            else if (tec_next >= TEC_BUSOFF) begin
                err_state_next = ST_BUSOFF;
            end
            else if ((tec_next >= TEC_PASSIVE) | (rec_next >= REC_PASSIVE))
            begin
                err_state_next = ST_PASSIVE;
            end
            else begin
                err_state_next = ST_ACTIVE;
            end

            // recessive run detector, shared with on_bus
            if (!rx_recessive) begin
                recessive_run_next = 4'd0;
            end
            else if (run_done) begin
                recessive_run_next = 4'd0;
            end
            else begin
                recessive_run_next = recessive_run + 4'd1;
            end

            // recovery counter, restarts on entry to bus off
            if (recover) begin
                run_count_next = 8'd0;
            end
            else if ((err_state_next == ST_BUSOFF) & ~bus_off) begin
                run_count_next = 8'd0;
            end
            else if (bus_off & run_done) begin
                run_count_next = run_count + 8'd1;
            end
            else begin
                run_count_next = run_count;
            end

            flag_prev_next = in_error_flag;
            flag_done_prev_next = flag_done;

            // flag form, captured at entry. Same value the bsp saw at that
            // sample point since err_state has not moved yet.
            if (flag_rise) begin
                flag_active_next = err_active;
            end
            else if (in_error_flag) begin
                flag_active_next = flag_active_q;
            end
            else begin
                flag_active_next = 1'b0;
            end

            if (in_flag) begin
                bit_err_charged_next = bit_err_charged | tx_bit_err_in_flag |
                                       rx_bit_err_in_flag;
            end
            else begin
                bit_err_charged_next = 1'b0;
            end

            // held ack error flops, cleared at the falling edge after
            // ack_exception_commit has read them. Note the window here is
            // the whole of in_error_flag, slightly wider than the six flag
            // bits, so this can charge where the spec would not. Never the
            // reverse.
            if (in_error_flag) begin
                ack_err_pending_next = ack_err_pending | ack_exception;
                dominant_seen_next = dominant_seen | flag_dominant;
            end
            else begin
                ack_err_pending_next = 1'b0;
                dominant_seen_next = 1'b0;
            end

        end
        else begin
            tec_next = tec;
            rec_next = rec;
            err_state_next = err_state;
            recessive_run_next = recessive_run;
            run_count_next = run_count;
            flag_prev_next = flag_prev;
            flag_active_next = flag_active_q;
            flag_done_prev_next = flag_done_prev;
            bit_err_charged_next = bit_err_charged;
            ack_err_pending_next = ack_err_pending;
            dominant_seen_next = dominant_seen;
        end

        // on_bus: first completed run after cfg_valid rose. The partial run
        // is cleared with it so a node with ten bits banked before init
        // does not assert ONBUS after one bit on the way out. run_count is
        // kept. Outside the sample_point_q gate on purpose, there are no
        // sample points while cfg_valid is low, and this later assignment
        // to recessive_run_next wins.
        if (!cfg_valid) begin
            on_bus_next = 1'b0;
            recessive_run_next = 4'd0;
        end
        else if (sample_point_q & run_done) begin
            on_bus_next = 1'b1;
        end
        else begin
            on_bus_next = on_bus;
        end
    end

    // REGISTERS
    // no cfg_valid term here, an init cycle must not be able to switch
    // fault confinement off. So SRST restores everything except ECR and
    // ESTAT, recovery is automatic anyway.
    always @(posedge can_clk or negedge rst_n) begin
        if (!rst_n) begin
            tec <= 9'd0;
            rec <= 8'd0;
            err_state <= ST_ACTIVE;
            recessive_run <= 4'd0;
            run_count <= 8'd0;
            on_bus <= 1'b0;
            flag_prev <= 1'b0;
            flag_active_q <= 1'b0;
            flag_done_prev <= 1'b0;
            bit_err_charged <= 1'b0;
            ack_err_pending <= 1'b0;
            dominant_seen <= 1'b0;
        end
        else begin
            tec <= tec_next;
            rec <= rec_next;
            err_state <= err_state_next;
            recessive_run <= recessive_run_next;
            run_count <= run_count_next;
            on_bus <= on_bus_next;
            flag_prev <= flag_prev_next;
            flag_active_q <= flag_active_next;
            flag_done_prev <= flag_done_prev_next;
            bit_err_charged <= bit_err_charged_next;
            ack_err_pending <= ack_err_pending_next;
            dominant_seen <= dominant_seen_next;
        end
    end

    // one cycle on the transition into bus off. No recovery interrupt,
    // the host sees that through ERRWRN dropping when TEC clears.
    always @(posedge can_clk or negedge rst_n) begin
        if (!rst_n) begin
            irq_bus_off <= 1'b0;
        end
        else if (sample_point_q & (err_state_next == ST_BUSOFF) & ~bus_off)
        begin
            irq_bus_off <= 1'b1;
        end
        else begin
            irq_bus_off <= 1'b0;
        end
    end

    // OUTPUTS
    // suspend only follows a message this node actually sent. is_tx clears
    // at an arbitration loss so a loser never suspends. No loop here,
    // is_tx is a register and S_SUSPEND does not re-read suspend_req.
    assign suspend_req = err_passive & is_transmitter;

    assign err_warn = (tec >= TEC_WARN) | (rec >= REC_WARN);

endmodule

`default_nettype wire
