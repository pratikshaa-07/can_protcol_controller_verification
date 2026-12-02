// Bit timing logic. Makes a sample point and a transmit point per bit from the free running can_clk and the synchronised bus level, and keeps them
// locked to the transmitter through hard sync and resync.

// Prescaler is a clock enable, never a divided clock. Three states, HALT, SEG1, SEG2, running sample point to sample point. One counter seg_cnt
// against one target seg_target.

`default_nettype none

module can_btl (
    input wire can_clk,
    input wire rst_n,

    input wire rx_sync, // recessive = 1
    input wire cfg_valid,// run enable

    // functional value is field + 1 for all four
    input wire [5:0] brp,
    input wire [3:0] tseg1,
    input wire [2:0] tseg2,
    input wire [1:0] sjw,

    // bsp interface
    input wire tx_bit,// value for the next bit
    input wire tx_enable,
    input wire sync_mode,// 1 hard sync, 0 resync

    output reg sample_point, // one cycle, end of PHASE_SEG1
    output wire rx_bit, // only valid while sample_point is high
    output reg tx_point,  // one cycle, bit boundary

    output reg can_tx  // recessive = 1
);

    // SEG_W covers the reachable value, a late edge can push the target to tseg1_func + sjw_eff = 20
    localparam integer TQ_W = 6;
    localparam integer SEG_W = 5;

    // config decode: every subtraction in the block is here and clamped at zero
    // SEG1 = SYNC_SEG + TSEG1, runs tseg1_func + 1 quanta
    wire [4:0] tseg1_func = {1'b0, tseg1} + 5'd1;

    // sjw clamped to tseg2. The other limit, SJW <= PHASE_SEG1, cannot be
    // checked here since TSEG1 lumps PROP_SEG and PHASE_SEG1 together.
    wire [2:0] sjw_min = ({1'b0, sjw} < tseg2) ? {1'b0, sjw} : tseg2;
    wire [2:0] sjw_eff = sjw_min + 3'd1;

    // smallest SEG2 count for which |e| <= sjw_eff
    wire [2:0] seg2_floor = ({1'b0, sjw} >= tseg2) ? 3'd0 : (tseg2 - {1'b0, sjw});

    // SEG2 target when the early correction is capped at sjw_eff
    wire [2:0] seg2_capped = (seg2_floor == 3'd0) ? 3'd0 : (seg2_floor - 3'd1);

    // 5 bit copies so every compare is 5 against 5
    wire [4:0] seg2_q = {2'b00, tseg2};
    wire [4:0] sjw_eff_q = {2'b00, sjw_eff};
    wire [4:0] seg2_floor_q = {2'b00, seg2_floor};
    wire [4:0] seg2_capped_q = {2'b00, seg2_capped};

    // prescaler
    // tq_en marks the last can_clk cycle of a quantum, so seg_cnt reads "quanta completed". Kept combinational, registering it would skew it
    // from the counter.
    reg [TQ_W-1:0] tq_cnt;
    reg [TQ_W-1:0] tq_cnt_next;

    wire tq_en = (tq_cnt == brp);

    always @* begin
        tq_cnt_next = tq_cnt;

        if (!cfg_valid) begin
            // held at zero so the first quantum after start is a whole one
            tq_cnt_next = 6'd0;
        end
        else if (tq_en) begin
            tq_cnt_next = 6'd0;
        end
        else begin
            tq_cnt_next = tq_cnt + 6'd1;
        end
    end

    always @(posedge can_clk or negedge rst_n) begin
        if (!rst_n) begin
            tq_cnt <= 6'd0;
        end
        else begin
            tq_cnt <= tq_cnt_next;
        end
    end

    // state
    localparam [1:0] S_HALT = 2'd0;
    localparam [1:0] S_SEG1 = 2'd1; // SYNC_SEG + PROP_SEG + PHASE_SEG1
    localparam [1:0] S_SEG2 = 2'd2; // PHASE_SEG2

    reg [1:0] present_state;
    reg [1:0] next_state;
    reg [SEG_W-1:0] seg_cnt;
    reg [SEG_W-1:0] seg_cnt_next;
    reg [SEG_W-1:0] seg_target;
    reg [SEG_W-1:0] seg_target_next;
    reg sync_done; // one sync per bit
    reg sync_done_next;
    reg sampled_bit; // bit seen at the last sample point
    reg sampled_bit_next;

    // edge qualification
    // previous sample point read recessive and the bus is dominant now.
    // This is a level compare against sampled_bit and not an edge detect,
    // so it stays true while the bus is dominant and sync_done is what
    // stops it firing every quantum.
    wire edge_qualified = tq_en & sampled_bit & ~rx_sync & ~sync_done;

    // hard sync just adopts the edge. Picking hard vs resync needs frame
    // state so the bsp does that.
    wire hard_sync = edge_qualified & sync_mode;

    // late edge. Last term: a node sending dominant does not resync on a
    // positive phase error. Uses can_tx, tx_bit already holds the next bit.
    wire resync_late = edge_qualified & ~sync_mode & (present_state == S_SEG1) & ~((~can_tx) & (seg_cnt != 5'd0));

    // early edge, never blocked. Our own edge always comes back late, so a
    // negative error can only be another node.
    wire resync_early = edge_qualified & ~sync_mode & (present_state == S_SEG2);

    // correction
    // in SEG1 e = seg_cnt, in SEG2 |e| = tseg2 - seg_cnt

    // late: target = tseg1_func + min(e, sjw_eff)
    wire [4:0] jump_late = (seg_cnt < sjw_eff_q) ? seg_cnt : sjw_eff_q;
    wire [4:0] target_late = tseg1_func + jump_late;

    // early: within the jump width end SEG2 now and skip the next SYNC_SEG,
    // beyond it cap at sjw_eff and keep SYNC_SEG
    wire early_within = (seg_cnt >= seg2_floor_q);
    wire [4:0] target_early = early_within ? seg_cnt : seg2_capped_q;

    // corrected target, applied before the compare so a late edge in the
    // same quantum as the nominal sample point just makes the compare fail
    reg [SEG_W-1:0] seg_target_eff;

    always @* begin
        seg_target_eff = seg_target;

        if (resync_late) begin
            seg_target_eff = target_late;
        end
        else if (resync_early) begin
            seg_target_eff = target_early;
        end
        else begin
            seg_target_eff = seg_target;
        end
    end

    // consumed in the same quantum that raises it, so a wire
    wire omit_sync = resync_early & early_within;

    // FSM
    always @* begin
        next_state = present_state;
        seg_cnt_next = seg_cnt;
        seg_target_next = seg_target;
        sync_done_next = sync_done;
        sampled_bit_next = sampled_bit;
        sample_point = 1'b0;
        tx_point = 1'b0;

        case (present_state)

            S_HALT: begin
                // re-arm to recessive so a stale dominant does not swallow
                // the first edge after restart
                sampled_bit_next = 1'b1;
                if (cfg_valid) begin
                    next_state = S_SEG1;
                    seg_cnt_next = 5'd0;
                    seg_target_next = tseg1_func;
                    sync_done_next = 1'b0;
                end
                else begin
                    next_state = S_HALT;
                    seg_cnt_next = 5'd0;
                end
            end

            // counting to the sample point
            S_SEG1: begin
                if (!cfg_valid) begin
                    next_state = S_HALT;
                    seg_cnt_next = 5'd0;
                end
                else if (hard_sync) begin
                    // no strobe, hard sync is a timing correction and only
                    // happens in bus idle. seg_cnt loads 1 because the
                    // quantum holding the edge is the new SYNC_SEG.
                    next_state = S_SEG1;
                    seg_cnt_next = 5'd1;
                    seg_target_next = tseg1_func;
                    sync_done_next = 1'b1;
                end
                else if (tq_en) begin
                    if (resync_late) begin
                        sync_done_next = 1'b1;
                    end
                    else begin
                        sync_done_next = sync_done;
                    end

                    if (seg_cnt == seg_target_eff) begin
                        sample_point = 1'b1;
                        sampled_bit_next = rx_sync;
                        next_state = S_SEG2;
                        seg_cnt_next = 5'd0;
                        seg_target_next = seg2_q;
                        sync_done_next = 1'b0;
                    end
                    else begin
                        seg_cnt_next = seg_cnt + 5'd1;
                        seg_target_next = seg_target_eff;
                    end
                end
                else begin
                    next_state = S_SEG1;
                end
            end

            // counting to the bit boundary
            S_SEG2: begin
                if (!cfg_valid) begin
                    next_state = S_HALT;
                    seg_cnt_next = 5'd0;
                end
                else if (hard_sync) begin
                    next_state = S_SEG1;
                    seg_cnt_next = 5'd1;
                    seg_target_next = tseg1_func;
                    sync_done_next = 1'b1;
                end
                else if (tq_en) begin
                    if (resync_early) begin
                        sync_done_next = 1'b1;
                    end
                    else begin
                        sync_done_next = sync_done;
                    end

                    if (seg_cnt == seg_target_eff) begin
                        tx_point = 1'b1;
                        next_state = S_SEG1;
                        // loading 1 skips the SYNC_SEG of the next bit
                        seg_cnt_next = omit_sync ? 5'd1 : 5'd0;
                        seg_target_next = tseg1_func;
                    end
                    else begin
                        seg_cnt_next = seg_cnt + 5'd1;
                        seg_target_next = seg_target_eff;
                    end
                end
                else begin
                    next_state = S_SEG2;
                end
            end

            // illegal code, go to HALT which drives recessive
            default: begin
                next_state = S_HALT;
                seg_cnt_next = 5'd0;
                seg_target_next = 5'd0;
                sync_done_next = 1'b0;
            end

        endcase
    end

    always @(posedge can_clk or negedge rst_n) begin
        if (!rst_n) begin
            present_state <= S_HALT;
            seg_cnt <= 5'd0;
            seg_target <= 5'd0;
            sync_done <= 1'b0;
            sampled_bit <= 1'b1;
        end
        else begin
            present_state <= next_state;
            seg_cnt <= seg_cnt_next;
            seg_target <= seg_target_next;
            sync_done <= sync_done_next;
            sampled_bit <= sampled_bit_next;
        end
    end

    // bus level
    // everything holding a bus level resets to 1, a 0 would drive dominant

    // unregistered, the bsp has only two cycles from sample_point to the
    // earliest tx_point
    assign rx_bit = rx_sync;

    // drive register, holds the pin for a whole bit while tx_bit moves.
    // Init forces it here and not just at the pin so nothing stale waits.
    always @(posedge can_clk or negedge rst_n) begin
        if (!rst_n) begin
            can_tx <= 1'b1;
        end
        else if (!cfg_valid) begin
            can_tx <= 1'b1;
        end
        else if (tx_point) begin
            if (tx_enable) begin
                can_tx <= tx_bit;
            end
            else begin
                can_tx <= 1'b1;
            end
        end
        else begin
            can_tx <= can_tx;
        end
    end

endmodule
