// Bit stream processor. Walks the frame field by field, decides what this node drives on each bit and what each received bit means.
// One FSM with a state per field and a single role flag is_transmitter, since arbitration can turn a transmitter into a receiver on any bit of
// the id field. can_stuff holds the run counter, can_crc the LFSR.

// Everything advances on sample_point. There are two register stages
// between sample_point and tx_point (stage one captures state, stage two
// captures tx_bit) and there is no room for a third, a shortened
// PHASE_SEG2 leaves exactly two can_clk cycles.

// Error counters and the error state live in can_eml. The five error types are detected here and reported as a typed strobe.

`default_nettype none

module can_bsp #(
    parameter integer MSG_W = 128
) (
    input wire can_clk,
    input wire rst_n,
    input wire cfg_valid,
    input wire sample_point,
    input wire rx_bit,          // only valid while sample_point is high
    input wire listen_only,
    input wire loopback,
    input wire single_shot,
    input wire tx_request,
    input wire tx_abort,
    input wire [MSG_W-1:0] tx_message,    // stable for the whole frame

    // from can_eml
    input wire err_active,      // 1 active flag, 0 passive
    input wire bus_off,
    input wire suspend_req,
    input wire on_bus,          // eleven recessive bits seen since start

    // to can_btl
    output reg tx_bit,          // registered
    output reg tx_enable,       // registered
    output wire sync_mode,      // 1 hard sync, 0 resync

    output wire [MSG_W-1:0] rx_message,
    output reg rx_valid,        // EOF bit 6 as receiver
    output reg tx_done,         // EOF bit 7 as transmitter
    output reg arb_lost,
    output reg [4:0] err_type,  // one bit per fired condition, ESR order
    output reg err_valid,
    output reg is_transmitter,
    output wire bus_idle,
    output reg tx_pend,         // SR.TXBFULL

    // to can_eml
    output reg rx_ack_ok,       // ack slot driven dominant
    output wire in_error_flag,
    output wire in_overload_flag,
    output reg flag_done,       // six flag bits are out
    output wire [2:0] flag_bit_cnt
);

    localparam DOMINANT = 1'b0;
    localparam RECESSIVE = 1'b1;

    localparam [4:0] S_IDLE = 5'd0;
    localparam [4:0] S_SOF = 5'd1;
    localparam [4:0] S_ID_BASE = 5'd2;
    localparam [4:0] S_RTR_SRR = 5'd3;
    localparam [4:0] S_IDE = 5'd4;
    localparam [4:0] S_ID_EXT = 5'd5;
    localparam [4:0] S_RTR_EXT = 5'd6;
    localparam [4:0] S_R1 = 5'd7;
    localparam [4:0] S_R0 = 5'd8;
    localparam [4:0] S_DLC = 5'd9;
    localparam [4:0] S_DATA = 5'd10;
    localparam [4:0] S_CRC_SEQ = 5'd11;
    localparam [4:0] S_CRC_DELIM = 5'd12;
    localparam [4:0] S_ACK_SLOT = 5'd13;
    localparam [4:0] S_ACK_DELIM = 5'd14;
    localparam [4:0] S_EOF = 5'd15;
    localparam [4:0] S_INTERMISSION = 5'd16;
    localparam [4:0] S_SUSPEND = 5'd17;
    localparam [4:0] S_ERROR_FLAG = 5'd18;
    localparam [4:0] S_ERROR_DELIM = 5'd19;
    localparam [4:0] S_OVERLOAD_FLAG = 5'd20;
    localparam [4:0] S_OVERLOAD_DELIM = 5'd21;

    // field length minus one
    localparam [5:0] LAST_ID_BASE = 6'd10;
    localparam [5:0] LAST_ID_EXT = 6'd17;
    localparam [5:0] LAST_DLC = 6'd3;
    localparam [5:0] LAST_CRC = 6'd14;
    localparam [5:0] LAST_EOF = 6'd6;
    localparam [5:0] LAST_INTER = 6'd2;
    localparam [5:0] LAST_SUSPEND = 6'd7;
    localparam [5:0] LAST_FLAG = 6'd5;

    // first bit after the six flag bits
    localparam [5:0] FLAG_END = LAST_FLAG + 6'd1;

    // delimiters are eight recessive bits, but the first one is the bit
    // that ended the flag so the state only spans seven
    localparam [5:0] LAST_DELIM = 6'd6;

    // err_type bit positions, same order as ESR
    localparam [4:0] ERR_NONE = 5'b00000;
    localparam integer ESR_CRCER = 0;
    localparam integer ESR_FMER = 1;
    localparam integer ESR_STER = 2;
    localparam integer ESR_BERR = 3;
    localparam integer ESR_ACKER = 4;

    // STATE
    reg [4:0] state;
    reg [4:0] state_next;
    reg [5:0] bit_cnt;          // position within the field
    reg [5:0] bit_cnt_next;
    reg is_transmitter_next;
    reg fmt_ext;                // latched IDE
    reg fmt_ext_next;
    reg rtr_lat;                // latched bit 13, overwritten at bit 33
    reg rtr_lat_next;
    reg [3:0] dlc_lat;
    reg [3:0] dlc_lat_next;
    reg [28:0] id_reg;          // id shift register
    reg [28:0] id_reg_next;
    reg [63:0] data_reg;        // left justified
    reg crc_mismatch;           // sticky for the frame
    reg crc_mismatch_next;

    // sticky "six flag bits out". bit_cnt keeps counting in the flag
    // states and wraps, so it cannot answer that on its own.
    reg flag_done_next;

    // flag form captured at entry. can_eml updates on the same strobe, so
    // reading err_active one bit later could see a state that this very
    // error moved.
    reg flag_form_act;
    reg flag_form_act_next;

    // byte staging, the committed byte is {data_stage, rx_bit}
    reg [6:0] data_stage;
    reg [6:0] data_stage_next;

    // pending transmission, held across arbitration loss for the retry
    reg tx_pend_next;
    reg tx_req_d;

    reg sample_point_d;         // stage two enable

    // combinational strobes from the FSM
    reg frame_start;            // stuff_clr and crc_init
    reg data_commit;
    reg rx_valid_set;
    reg tx_done_set;
    reg arb_lost_set;
    reg err_valid_set;
    reg [4:0] err_type_set;
    reg rx_ack_ok_set;
    reg form_err;
    reg ack_err;
    reg crc_err;

    // Tx MESSAGE FIELDS
    // read positionally so a retry needs no reload. Layout is
    // {TXB_DW2, TXB_DW1, TXB_DLC, TXB_ID}, word 1 only carries the DLC.
    wire [10:0] tx_id_std = tx_message[31:21];
    wire tx_srr_rtr = tx_message[20];            // RTR standard, SRR extended
    wire tx_ide = tx_message[19];
    wire [17:0] tx_id_ext = tx_message[18:1];
    wire tx_rtr_ext = tx_message[0];
    wire [3:0] tx_dlc = tx_message[63:60];

    // byte 0 is the MSB of word 1, so the two data words swap
    wire [63:0] tx_data = {tx_message[95:64], tx_message[127:96]};

    // MSB first, so the index counts down
    wire [3:0] idx_id_base = 4'd10 - bit_cnt[3:0];
    wire [4:0] idx_id_ext = 5'd17 - bit_cnt[4:0];
    wire [1:0] idx_dlc = 2'd3 - bit_cnt[1:0];
    wire [5:0] idx_data = 6'd63 - bit_cnt;

    // DERIVED FROM THE LATCHED FIELDS
    // everything below comes from the monitored stream and not from
    // tx_message, that is what makes the mid frame role change free

    // codes above 8 still mean eight bytes. dlc_lat is at least 1 when
    // DATA is entered so no underflow.
    wire [5:0] data_last = (dlc_lat >= 4'd8) ? 6'd63 : ({dlc_lat[2:0], 3'b000} - 6'd1);

    // byte 0 sits at data_reg[63:56]
    wire [5:0] lane_base = {(3'd7 - bit_cnt[5:3]), 3'b000};

    // STUFFING AND CRC WINDOWS
    // neither includes SOF. A receiver is still in IDLE for that bit and a
    // transmitter drives it from SOF, so frame_start accounts for it in
    // can_stuff instead. For the CRC it is a no-op anyway, SOF is dominant
    // into a zero register.
    wire in_arb_ctrl = (state == S_ID_BASE) | (state == S_RTR_SRR) | (state == S_IDE) | (state == S_ID_EXT) | (state == S_RTR_EXT) | (state == S_R1) |
                       (state == S_R0) | (state == S_DLC) | (state == S_DATA);

    wire is_stuff_bit;
    wire stuff_value;
    wire stuff_error;
    wire crc_msb;

    // the last term keeps can_stuff armed for a stuff bit owed after the
    // fifteenth CRC bit. The FSM is already in CRC_DELIM and blind to it.
    wire stuff_en = in_arb_ctrl | (state == S_CRC_SEQ) | ((state == S_CRC_DELIM) & is_stuff_bit);

    wire crc_en = in_arb_ctrl;
    wire crc_shift = (state == S_CRC_SEQ);

    can_stuff u_can_stuff (
        .can_clk(can_clk),
        .rst_n(rst_n),
        .stuff_clr(frame_start),
        .stuff_en(stuff_en),
        .bit_valid(sample_point),
        .rx_bit(rx_bit),
        .is_stuff_bit(is_stuff_bit),
        .stuff_value(stuff_value),
        .stuff_error(stuff_error)
    );

    // stuff bits never feed the CRC
    can_crc u_can_crc (
        .can_clk(can_clk),
        .rst_n(rst_n),
        .crc_init(frame_start),
        .crc_en(crc_en),
        .crc_shift(crc_shift),
        .bit_valid(sample_point & ~is_stuff_bit),
        .crc_in(rx_bit),
        .crc_msb(crc_msb)
    );

    // ARBITRATION AND BIT ERRORS
    // window set by our own format. SOF is outside it, a node that drove
    // SOF and saw recessive has a hardware fault and gets a bit error.
    wire arb_active = is_transmitter & ( (state == S_ID_BASE) | (state == S_RTR_SRR) |
                      (tx_ide & ( (state == S_IDE) | (state == S_ID_EXT) | (state == S_RTR_EXT) )) );

    wire in_flag = (state == S_ERROR_FLAG) | (state == S_OVERLOAD_FLAG);
    wire in_delim = (state == S_ERROR_DELIM) | (state == S_OVERLOAD_DELIM);

    // one bit wider than the flag_done sent to can_eml: the exit needs
    // "six bits gone" while rule 6 needs one more, otherwise the delimiter
    // would carry nine recessive bits
    wire flag_done_eff = flag_done | (bit_cnt == FLAG_END);

    // interframe space. is_transmitter is still set but nothing is driven,
    // and a dominant here means overload or SOF, not a bit error.
    wire in_ifs = (state == S_INTERMISSION) | (state == S_SUSPEND) | (state == S_IDLE);

    // monitoring is on whenever we drive, including inside a flag, or rules 4 and 5 would have nothing to detect.
    // sent dominant, saw recessive: always a bit error, our own driver
    // failed. No exceptions, not even during arbitration.
    wire bit_err_dom = tx_enable & (tx_bit == DOMINANT) & (rx_bit == RECESSIVE);

    // sent recessive, saw dominant: not during arbitration (that is a loss),
    // the ack slot, a flag (other nodes hold the bus dominant) or a
    // delimiter (form check covers it)
    wire bit_err_rec = tx_enable & (tx_bit == RECESSIVE) & (rx_bit == DOMINANT) &
                        ~arb_active & (state != S_ACK_SLOT) & ~in_flag & ~in_delim;

    wire bit_error = bit_err_dom | bit_err_rec;

    // on the physical bus bit, stuff bits included
    wire arb_loss = arb_active & tx_enable & (tx_bit == RECESSIVE) & (rx_bit == DOMINANT);

    // ack: receiver, CRC ok, not listen only, not bus off. Not gated by
    // the acceptance filter. rx_ack_ok is derived from this so the
    // ~bus_off term matters even though tx_enable is forced low anyway.
    wire ack_drive = (state == S_ACK_SLOT) & ~is_transmitter & ~crc_mismatch & ~listen_only & ~bus_off;

    wire tx_req_rise = tx_request & ~tx_req_d;

    // listen only blocks transmission unless loopback is on, same as the tx_enable force. Without that term both bits set would leave the
    // FSM stuck in IDLE.
    wire tx_ready = tx_pend & ~tx_abort & ~bus_off & on_bus & ~(listen_only & ~loopback);

    // FRAME FSM
    always @* begin
        state_next = state;
        bit_cnt_next = bit_cnt;
        is_transmitter_next = is_transmitter;
        fmt_ext_next = fmt_ext;
        rtr_lat_next = rtr_lat;
        dlc_lat_next = dlc_lat;
        id_reg_next = id_reg;
        data_stage_next = data_stage;
        crc_mismatch_next = crc_mismatch;
        tx_pend_next = tx_pend;
        flag_done_next = flag_done;
        flag_form_act_next = flag_form_act;

        frame_start = 1'b0;
        data_commit = 1'b0;
        rx_valid_set = 1'b0;
        tx_done_set = 1'b0;
        arb_lost_set = 1'b0;
        err_valid_set = 1'b0;
        err_type_set = ERR_NONE;
        rx_ack_ok_set = 1'b0;
        form_err = 1'b0;
        ack_err = 1'b0;
        crc_err = 1'b0;

        if (!cfg_valid) begin
            // init mode. Held in IDLE and the pending request dropped, so
            // nothing goes out with a message written for the old config.
            state_next = S_IDLE;
            bit_cnt_next = 6'd0;
            is_transmitter_next = 1'b0;
            crc_mismatch_next = 1'b0;
            tx_pend_next = 1'b0;
            flag_done_next = 1'b0;
        end
        else if (sample_point) begin

            // a stuff bit is invisible to the frame: no count, no state
            // change, no capture. Bit errors, arbitration loss and stuff
            // errors are handled after the case since they live on the
            // physical stream.
            if (!is_stuff_bit) begin
                case (state)

                    S_IDLE: begin
                        // dominant before on_bus is not an SOF, we have no
                        // idea where in a frame we are. Receiving beats a
                        // pending transmission on purpose.
                        if ((rx_bit == DOMINANT) & on_bus) begin
                            state_next = S_ID_BASE;
                            bit_cnt_next = 6'd0;
                            is_transmitter_next = 1'b0;
                            frame_start = 1'b1;
                        end
                        else if (tx_ready) begin
                            state_next = S_SOF;
                            bit_cnt_next = 6'd0;
                            is_transmitter_next = 1'b1;
                            frame_start = 1'b1;
                        end
                        else begin
                            state_next = S_IDLE;
                            is_transmitter_next = 1'b0;
                        end
                    end

                    // transmitter only. No form check, bit_err_dom covers it.
                    S_SOF: begin
                        state_next = S_ID_BASE;
                        bit_cnt_next = 6'd0;
                    end

                    // ID-28 down to ID-18, same for both formats
                    S_ID_BASE: begin
                        id_reg_next = {id_reg[27:0], rx_bit};
                        if (bit_cnt == LAST_ID_BASE) begin
                            state_next = S_RTR_SRR;
                            bit_cnt_next = 6'd0;
                        end
                        else begin
                            bit_cnt_next = bit_cnt + 6'd1;
                        end
                    end

                    // RTR if standard, SRR if extended, IDE tells next bit
                    S_RTR_SRR: begin
                        rtr_lat_next = rx_bit;
                        state_next = S_IDE;
                        bit_cnt_next = 6'd0;
                    end

                    S_IDE: begin
                        fmt_ext_next = rx_bit;
                        if (rx_bit == RECESSIVE) begin
                            state_next = S_ID_EXT;
                        end
                        else begin
                            state_next = S_R0;
                        end
                        bit_cnt_next = 6'd0;
                    end

                    // ID-17 down to ID-0, same shift register continues
                    S_ID_EXT: begin
                        id_reg_next = {id_reg[27:0], rx_bit};
                        if (bit_cnt == LAST_ID_EXT) begin
                            state_next = S_RTR_EXT;
                            bit_cnt_next = 6'd0;
                        end
                        else begin
                            bit_cnt_next = bit_cnt + 6'd1;
                        end
                    end

                    // the real RTR of an extended frame
                    S_RTR_EXT: begin
                        rtr_lat_next = rx_bit;
                        state_next = S_R1;
                        bit_cnt_next = 6'd0;
                    end

                    // reserved bits, sent dominant and not checked on rx
                    S_R1: begin
                        state_next = S_R0;
                        bit_cnt_next = 6'd0;
                    end

                    S_R0: begin
                        state_next = S_DLC;
                        bit_cnt_next = 6'd0;
                    end

                    // DATA is skipped for a remote frame and for DLC 0,
                    // both checks are needed
                    S_DLC: begin
                        dlc_lat_next = {dlc_lat[2:0], rx_bit};
                        if (bit_cnt == LAST_DLC) begin
                            if (rtr_lat | (dlc_lat_next == 4'd0)) begin
                                state_next = S_CRC_SEQ;
                            end
                            else begin
                                state_next = S_DATA;
                            end
                            bit_cnt_next = 6'd0;
                        end
                        else begin
                            bit_cnt_next = bit_cnt + 6'd1;
                        end
                    end

                    // captured by byte lane write so a short frame ends up
                    // left justified with no shift needed. bit_cnt[5:3] is
                    // the byte, [2:0] the bit.
                    S_DATA: begin
                        data_stage_next = {data_stage[5:0], rx_bit};
                        if (bit_cnt[2:0] == 3'd7) begin
                            data_commit = 1'b1;
                        end
                        else begin
                            data_commit = 1'b0;
                        end

                        if (bit_cnt == data_last) begin
                            state_next = S_CRC_SEQ;
                            bit_cnt_next = 6'd0;
                        end
                        else begin
                            bit_cnt_next = bit_cnt + 6'd1;
                        end
                    end

                    // transmitter drives crc_msb, receiver compares into
                    // the sticky flag. Exit is a plain counter compare, an
                    // owed stuff bit after the last CRC bit is absorbed in
                    // CRC_DELIM by the is_stuff_bit gate.
                    S_CRC_SEQ: begin
                        if (rx_bit != crc_msb) begin
                            crc_mismatch_next = 1'b1;
                        end
                        else begin
                            crc_mismatch_next = crc_mismatch;
                        end

                        if (bit_cnt == LAST_CRC) begin
                            state_next = S_CRC_DELIM;
                            bit_cnt_next = 6'd0;
                        end
                        else begin
                            bit_cnt_next = bit_cnt + 6'd1;
                        end
                    end

                    // one recessive bit
                    S_CRC_DELIM: begin
                        if (rx_bit == DOMINANT) begin
                            form_err = 1'b1;
                        end
                        else begin
                            form_err = 1'b0;
                        end
                        state_next = S_ACK_SLOT;
                        bit_cnt_next = 6'd0;
                    end

                    // transmitter expects dominant here. Also where the REC
                    // decrement is judged, not at rx_valid seven bits later.
                    S_ACK_SLOT: begin
                        // in loopback the receive source is our own drive,
                        // so a transmitter always reads its own recessive
                        // ack slot back. Ignore the ack in that mode.
                        if (is_transmitter & (rx_bit == RECESSIVE) & ~loopback) begin
                            ack_err = 1'b1;
                        end
                        else begin
                            ack_err = 1'b0;
                        end
                        if (ack_drive) begin
                            rx_ack_ok_set = 1'b1;
                        end
                        else begin
                            rx_ack_ok_set = 1'b0;
                        end
                        state_next = S_ACK_DELIM;
                        bit_cnt_next = 6'd0;
                    end

                    // one recessive bit. A CRC error is signalled here and
                    // not at the end of the CRC field, its flag starts one
                    // bit after the ack delimiter.
                    S_ACK_DELIM: begin
                        if (rx_bit == DOMINANT) begin
                            form_err = 1'b1;
                        end
                        else begin
                            form_err = 1'b0;
                        end
                        if (crc_mismatch & ~is_transmitter) begin
                            crc_err = 1'b1;
                        end
                        else begin
                            crc_err = 1'b0;
                        end
                        state_next = S_EOF;
                        bit_cnt_next = 6'd0;
                    end

                    // seven recessive bits. A receiver does not treat a
                    // dominant last bit as a form error, that is a slightly
                    // early neighbour starting its next frame.
                    S_EOF: begin
                        if ((rx_bit == DOMINANT) &
                            ((bit_cnt != LAST_EOF) | is_transmitter)) begin
                            form_err = 1'b1;
                        end
                        else begin
                            form_err = 1'b0;
                        end

                        if (bit_cnt == (LAST_EOF - 6'd1)) begin
                            // receiver validation point. In loopback the
                            // transmitter delivers to itself as well, so
                            // one frame sets both RXOK and TXOK.
                            if (!is_transmitter | loopback) begin
                                rx_valid_set = 1'b1;
                            end
                            else begin
                                rx_valid_set = 1'b0;
                            end
                        end
                        else begin
                            rx_valid_set = 1'b0;
                        end

                        if (bit_cnt == LAST_EOF) begin
                            // transmitter validation point
                            if (is_transmitter) begin
                                tx_done_set = 1'b1;
                                tx_pend_next = 1'b0;
                            end
                            else begin
                                tx_done_set = 1'b0;
                            end
                            state_next = S_INTERMISSION;
                            bit_cnt_next = 6'd0;
                        end
                        else begin
                            bit_cnt_next = bit_cnt + 6'd1;
                        end
                    end

                    // three recessive bits. Dominant in bit 1 or 2 is an
                    // overload, in bit 3 it is an SOF and we go straight to
                    // ID_BASE without sending one ourselves.
                    S_INTERMISSION: begin
                        if (rx_bit == DOMINANT) begin
                            if (bit_cnt == LAST_INTER) begin
                                state_next = S_ID_BASE;
                                bit_cnt_next = 6'd0;
                                frame_start = 1'b1;
                                if (tx_ready) begin
                                    is_transmitter_next = 1'b1;
                                end
                                else begin
                                    is_transmitter_next = 1'b0;
                                end
                            end
                            else begin
                                state_next = S_OVERLOAD_FLAG;
                                bit_cnt_next = 6'd0;
                            end
                        end
                        else if (bit_cnt == LAST_INTER) begin
                            // A pending transmission commits here, not one
                            // bit later from IDLE, or a conformant node
                            // always beats us to the bus. Suspend is
                            // checked first, a passive former transmitter
                            // has to wait eight bits before sending again.
                            if (suspend_req & is_transmitter) begin
                                state_next = S_SUSPEND;
                                bit_cnt_next = 6'd0;
                                is_transmitter_next = 1'b0;
                            end
                            else if (tx_ready) begin
                                state_next = S_SOF;
                                bit_cnt_next = 6'd0;
                                is_transmitter_next = 1'b1;
                                frame_start = 1'b1;
                            end
                            else begin
                                state_next = S_IDLE;
                                bit_cnt_next = 6'd0;
                                is_transmitter_next = 1'b0;
                            end
                        end
                        else begin
                            state_next = S_INTERMISSION;
                            bit_cnt_next = bit_cnt + 6'd1;
                        end
                    end

                    // eight recessive bits, a dominant means someone else
                    // started and we receive
                    S_SUSPEND: begin
                        if (rx_bit == DOMINANT) begin
                            state_next = S_ID_BASE;
                            bit_cnt_next = 6'd0;
                            is_transmitter_next = 1'b0;
                            frame_start = 1'b1;
                        end
                        else if (bit_cnt == LAST_SUSPEND) begin
                            if (tx_ready) begin
                                state_next = S_SOF;
                                bit_cnt_next = 6'd0;
                                is_transmitter_next = 1'b1;
                                frame_start = 1'b1;
                            end
                            else begin
                                state_next = S_IDLE;
                                bit_cnt_next = 6'd0;
                            end
                        end
                        else begin
                            bit_cnt_next = bit_cnt + 6'd1;
                        end
                    end

                    // six flag bits, then wait for the bus to go recessive.
                    // bit_cnt keeps counting (and wrapping) through the wait
                    // so can_eml can count the dominant run for rule 6.
                    S_ERROR_FLAG: begin
                        if (flag_done_eff & (rx_bit == RECESSIVE)) begin
                            state_next = S_ERROR_DELIM;
                            bit_cnt_next = 6'd0;
                        end
                        else begin
                            state_next = S_ERROR_FLAG;
                            bit_cnt_next = bit_cnt + 6'd1;
                        end
                    end

                    S_OVERLOAD_FLAG: begin
                        if (flag_done_eff & (rx_bit == RECESSIVE)) begin
                            state_next = S_OVERLOAD_DELIM;
                            bit_cnt_next = 6'd0;
                        end
                        else begin
                            state_next = S_OVERLOAD_FLAG;
                            bit_cnt_next = bit_cnt + 6'd1;
                        end
                    end

                    // form check on bits 2 to 7. A dominant on the last bit
                    // is an overload condition and must not charge anything.
                    S_ERROR_DELIM: begin
                        if ((rx_bit == DOMINANT) & (bit_cnt != LAST_DELIM))
                        begin
                            form_err = 1'b1;
                        end
                        else begin
                            form_err = 1'b0;
                        end

                        if (bit_cnt == LAST_DELIM) begin
                            if (rx_bit == DOMINANT) begin
                                state_next = S_OVERLOAD_FLAG;
                                bit_cnt_next = 6'd0;
                            end
                            else begin
                                state_next = S_INTERMISSION;
                                bit_cnt_next = 6'd0;
                            end
                        end
                        else begin
                            bit_cnt_next = bit_cnt + 6'd1;
                        end
                    end

                    S_OVERLOAD_DELIM: begin
                        if ((rx_bit == DOMINANT) & (bit_cnt != LAST_DELIM))
                        begin
                            form_err = 1'b1;
                        end
                        else begin
                            form_err = 1'b0;
                        end

                        if (bit_cnt == LAST_DELIM) begin
                            if (rx_bit == DOMINANT) begin
                                state_next = S_OVERLOAD_FLAG;
                                bit_cnt_next = 6'd0;
                            end
                            else begin
                                state_next = S_INTERMISSION;
                                bit_cnt_next = 6'd0;
                            end
                        end
                        else begin
                            bit_cnt_next = bit_cnt + 6'd1;
                        end
                    end

                    // illegal code. ERROR_FLAG rather than IDLE so a broken
                    // node charges TEC and removes itself from the bus.
                    // Listen only cannot send a flag. is_transmitter is kept
                    // so the right counter gets charged.
                    default: begin
                        if (listen_only) begin
                            state_next = S_IDLE;
                        end
                        else begin
                            state_next = S_ERROR_FLAG;
                        end
                        bit_cnt_next = 6'd0;
                        crc_mismatch_next = 1'b0;
                    end

                endcase
            end
            else begin
                // stuff bit, nothing moves
                state_next = state;
                bit_cnt_next = bit_cnt;
                id_reg_next = id_reg;
                data_stage_next = data_stage;
                crc_mismatch_next = crc_mismatch;
                data_commit = 1'b0;
            end

            // cleared in one place only. Without this one bad CRC would
            // leave every later frame unacknowledged.
            if (frame_start) begin
                crc_mismatch_next = 1'b0;
            end
            else begin
                crc_mismatch_next = crc_mismatch_next;
            end

            // arbitration loss, can happen on a stuff bit so it is outside
            // the gate. is_transmitter clears here and tx_enable follows one
            // cycle later, so no extra bit gets driven. Nothing else changes,
            // the counters were already tracking the bus.
            if (arb_loss) begin
                is_transmitter_next = 1'b0;
                arb_lost_set = 1'b1;
                if (single_shot) begin
                    tx_pend_next = 1'b0;   // no retry in single shot
                end
                else begin
                    tx_pend_next = tx_pend_next;
                end
            end
            else begin
                arb_lost_set = 1'b0;
            end

            // error override. One bit per fired condition, no priority,
            // more than one can be set on the same bit.
            if (bit_error | stuff_error | form_err | ack_err | crc_err) begin
                err_valid_set = 1'b1;

                err_type_set[ESR_ACKER] = ack_err;
                err_type_set[ESR_BERR] = bit_error;
                err_type_set[ESR_STER] = stuff_error;
                err_type_set[ESR_FMER] = form_err;
                err_type_set[ESR_CRCER] = crc_err;

                // frame abandoned, no validation strobe
                rx_valid_set = 1'b0;
                tx_done_set = 1'b0;
                rx_ack_ok_set = 1'b0;

                // flag takes the next bit. An error while already sending a
                // flag does not restart it, that would also reset the
                // dominant run count rule 6 reads.
                if (!in_flag) begin
                    state_next = S_ERROR_FLAG;
                    bit_cnt_next = 6'd0;
                end
                else begin
                    state_next = state_next;
                    bit_cnt_next = bit_cnt_next;
                end

                if (is_transmitter & single_shot) begin
                    tx_pend_next = 1'b0;
                end
                else begin
                    tx_pend_next = tx_pend_next;
                end
            end
            else begin
                err_valid_set = 1'b0;
                err_type_set = ERR_NONE;
            end

            // flag entry, last so state_next is settled. Catches every
            // entry path including the illegal state default.
            if ((state_next == S_ERROR_FLAG) | (state_next == S_OVERLOAD_FLAG))
            begin
                if (!in_flag) begin
                    flag_done_next = 1'b0;
                    flag_form_act_next = err_active;
                end
                else if (bit_cnt == FLAG_END) begin
                    flag_done_next = 1'b1;
                    flag_form_act_next = flag_form_act;
                end
                else begin
                    flag_done_next = flag_done;
                    flag_form_act_next = flag_form_act;
                end
            end
            else begin
                // held rather than cleared, can_eml qualifies it with the
                // flag states anyway
                flag_done_next = flag_done;
                flag_form_act_next = flag_form_act;
            end
        end
        else begin
            state_next = state;
        end

        // pending transmission, outside the sample point gate. Abort clears,
        // the FSM above clears on completion, a new request sets and wins.
        // An abort after the commit does not stop the frame on the wire.
        if (cfg_valid) begin
            if (tx_req_rise) begin
                tx_pend_next = 1'b1;
            end
            else if (tx_abort) begin
                tx_pend_next = 1'b0;
            end
            else begin
                // keep what the FSM decided, not the register, the EOF and
                // error branches may have cleared it on this sample point
                tx_pend_next = tx_pend_next;
            end
        end
        else begin
            tx_pend_next = 1'b0;
        end
    end

    // STAGE ONE
    always @(posedge can_clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_IDLE;
            bit_cnt <= 6'd0;
            is_transmitter <= 1'b0;
            fmt_ext <= 1'b0;
            rtr_lat <= 1'b0;
            dlc_lat <= 4'd0;
            id_reg <= 29'd0;
            data_stage <= 7'd0;
            crc_mismatch <= 1'b0;
            tx_pend <= 1'b0;
            flag_done <= 1'b0;
            flag_form_act <= 1'b1;   // active out of reset
        end
        else begin
            state <= state_next;
            bit_cnt <= bit_cnt_next;
            is_transmitter <= is_transmitter_next;
            fmt_ext <= fmt_ext_next;
            rtr_lat <= rtr_lat_next;
            dlc_lat <= dlc_lat_next;
            id_reg <= id_reg_next;
            data_stage <= data_stage_next;
            crc_mismatch <= crc_mismatch_next;
            tx_pend <= tx_pend_next;
            flag_done <= flag_done_next;
            flag_form_act <= flag_form_act_next;
        end
    end

    // data capture. Cleared at frame_start so a short frame does not carry
    // the previous frame's bytes in the unused lanes.
    always @(posedge can_clk or negedge rst_n) begin
        if (!rst_n) begin
            data_reg <= 64'd0;
        end
        else if (frame_start) begin
            data_reg <= 64'd0;
        end
        else if (data_commit) begin
            data_reg[lane_base +: 8] <= {data_stage[6:0], rx_bit};
        end
        else begin
            data_reg <= data_reg;
        end
    end

    always @(posedge can_clk or negedge rst_n) begin
        if (!rst_n) begin
            rx_valid <= 1'b0;
            tx_done <= 1'b0;
            arb_lost <= 1'b0;
            err_valid <= 1'b0;
            err_type <= ERR_NONE;
            rx_ack_ok <= 1'b0;
        end
        else if (sample_point) begin
            rx_valid <= rx_valid_set;
            tx_done <= tx_done_set;
            arb_lost <= arb_lost_set;
            err_valid <= err_valid_set;
            rx_ack_ok <= rx_ack_ok_set;
            // err_type is held, the CDC layer reads it on the err_valid edge
            if (err_valid_set) begin
                err_type <= err_type_set;
            end
            else begin
                err_type <= err_type;
            end
        end
        else begin
            rx_valid <= 1'b0;
            tx_done <= 1'b0;
            arb_lost <= 1'b0;
            err_valid <= 1'b0;
            err_type <= err_type;
            rx_ack_ok <= 1'b0;
        end
    end

    always @(posedge can_clk or negedge rst_n) begin
        if (!rst_n) begin
            tx_req_d <= 1'b0;
            sample_point_d <= 1'b0;
        end
        else begin
            tx_req_d <= tx_request;
            sample_point_d <= sample_point;
        end
    end

    // Tx SOURCE MUX
    // stuff bit first, then the state, then the role gate as a separate
    // stage below
    reg tx_src;

    always @* begin
        tx_src = RECESSIVE;

        if (is_stuff_bit) begin
            tx_src = stuff_value;
        end
        else begin
            case (state)
                S_IDLE: tx_src = RECESSIVE;
                S_SOF: tx_src = DOMINANT;
                S_ID_BASE: tx_src = tx_id_std[idx_id_base];
                // SRR of an extended frame must be recessive, read from
                // tx_message and not from the latch
                S_RTR_SRR: tx_src = tx_ide ? RECESSIVE : tx_srr_rtr;
                S_IDE: tx_src = tx_ide;
                S_ID_EXT: tx_src = tx_id_ext[idx_id_ext];
                S_RTR_EXT: tx_src = tx_rtr_ext;
                S_R1: tx_src = DOMINANT;
                S_R0: tx_src = DOMINANT;
                S_DLC: tx_src = tx_dlc[idx_dlc];
                S_DATA: tx_src = tx_data[idx_data];
                S_CRC_SEQ: tx_src = crc_msb;
                S_CRC_DELIM: tx_src = RECESSIVE;
                S_ACK_SLOT: tx_src = RECESSIVE;   // receiver ack is in the role gate
                S_ACK_DELIM: tx_src = RECESSIVE;
                S_EOF: tx_src = RECESSIVE;
                S_INTERMISSION: tx_src = RECESSIVE;
                S_SUSPEND: tx_src = RECESSIVE;
                // six flag bits in the captured form, then recessive.
                // flag_done_eff and not bit_cnt, the counter wraps.
                S_ERROR_FLAG: begin
                    if (!flag_done_eff) begin
                        tx_src = flag_form_act ? DOMINANT : RECESSIVE;
                    end
                    else begin
                        tx_src = RECESSIVE;
                    end
                end
                S_ERROR_DELIM: tx_src = RECESSIVE;
                // overload flag is always dominant
                S_OVERLOAD_FLAG: begin
                    if (!flag_done_eff) begin
                        tx_src = DOMINANT;
                    end
                    else begin
                        tx_src = RECESSIVE;
                    end
                end
                S_OVERLOAD_DELIM: tx_src = RECESSIVE;
                default: tx_src = RECESSIVE;
            endcase
        end
    end

    // role gate. A receiver only drives the ack slot and a flag.
    reg tx_val;
    reg tx_drv;

    always @* begin
        tx_val = RECESSIVE;
        tx_drv = 1'b0;

        if (is_transmitter & ~in_ifs) begin
            tx_val = tx_src;
            tx_drv = 1'b1;
        end
        else if (ack_drive) begin
            tx_val = DOMINANT;
            tx_drv = 1'b1;
        end
        else if (in_flag) begin
            tx_val = tx_src;
            tx_drv = 1'b1;
        end
        else begin
            tx_val = RECESSIVE;
            tx_drv = 1'b0;
        end
    end

    // mode force. listen_only yields to loopback, otherwise with both bits
    // set the loopback path just sees an idle bus. bus_off is never
    // overridden.
    wire tx_en_mux = tx_drv & ~bus_off & ~(listen_only & ~loopback) & cfg_valid;

    // STAGE TWO
    // tx_bit resets recessive, a zero here would hold the bus dominant
    always @(posedge can_clk or negedge rst_n) begin
        if (!rst_n) begin
            tx_bit <= RECESSIVE;
            tx_enable <= 1'b0;
        end
        else if (!cfg_valid) begin
            tx_bit <= RECESSIVE;
            tx_enable <= 1'b0;
        end
        else if (sample_point_d) begin
            tx_bit <= tx_val;
            tx_enable <= tx_en_mux;
        end
        else begin
            tx_bit <= tx_bit;
            tx_enable <= tx_enable;
        end
    end

    // RECEIVE ASSEMBLY
    // word 0: ID[28:18] in 31:21, SRR/RTR in 20, IDE in 19, ID[17:0] in
    // 18:1, RTR in 0. For an extended frame bit 20 is a constant 1, SRR
    // carries nothing and rtr_lat holds the real RTR by then.
    wire [31:0] rx_word0 = fmt_ext ?
                           {id_reg[28:18], 1'b1, 1'b1, id_reg[17:0], rtr_lat} :
                           {id_reg[10:0], rtr_lat, 1'b0, 18'd0, 1'b0};

    wire [31:0] rx_word1 = {dlc_lat, 28'd0};

    assign rx_message = {data_reg[31:0], data_reg[63:32], rx_word1, rx_word0};

    // OUTPUTS
    // hard sync only in bus idle. Intermission is not idle here on purpose,
    // the SOF at intermission bit 3 gets a resync which is enough.
    assign sync_mode = (state == S_IDLE);

    assign bus_idle = (state == S_IDLE);

    // rx_ack_ok is a registered strobe (one cycle after its sample point),
    // these decode registers that update on the sample point. can_eml is
    // built to that skew.
    assign in_error_flag = (state == S_ERROR_FLAG);
    assign in_overload_flag = (state == S_OVERLOAD_FLAG);
    assign flag_bit_cnt = bit_cnt[2:0];

endmodule
