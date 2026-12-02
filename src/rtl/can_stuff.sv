// Bit stuffing and destuffing. Counts equal bits on the bus, marks the
// next slot as a stuff bit after five, flags the sixth as a stuff error.


// The counter sees the physical stream, stuff bits included, and does not
// reset at field boundaries. Only stuff_clr reloads it, once per frame.
// is_stuff_bit is registered, it was decided at the previous sample point.

`default_nettype none

module can_stuff (
    input wire can_clk,
    input wire rst_n,

    input wire stuff_clr, // reload for SOF
    input wire stuff_en, // inside the stuffed region
    input wire bit_valid, // sample_point
    input wire rx_bit, // recessive = 1

    output wire is_stuff_bit, // this slot is a stuff bit
    output wire stuff_value,  // value it has to take
    output wire stuff_error // six equal bits
);

    localparam [2:0] RUN_MAX = 3'd5;
    localparam DOMINANT = 1'b0;

    reg [2:0] stuff_cnt;
    reg [2:0] stuff_cnt_next;
    reg signal_last;
    reg signal_last_next;
    reg is_stuff;
    reg is_stuff_next;

    // level compare with the last sampled bit, not an edge detect
    wire same_level = (rx_bit == signal_last);

    always @* begin
        stuff_cnt_next = stuff_cnt;
        signal_last_next = signal_last;
        is_stuff_next = is_stuff;

        if (stuff_clr) begin
            // load one dominant bit for SOF, the bsp does not enable
            // stuffing in IDLE or SOF so it would otherwise be missed
            stuff_cnt_next = 3'd1;
            signal_last_next = DOMINANT;
            is_stuff_next = 1'b0;
        end
        else if (!stuff_en) begin
            // hold the count but drop is_stuff, a stale 1 would freeze
            // the bsp bit counter in the fixed form fields
            stuff_cnt_next = stuff_cnt;
            signal_last_next = signal_last;
            is_stuff_next = 1'b0;
        end
        else if (bit_valid) begin
            signal_last_next = rx_bit;

            if (same_level) begin
                if (stuff_cnt == RUN_MAX) begin
                    // sixth equal bit, hold at five. The bsp leaves for
                    // ERROR_FLAG on this same sample point.
                    stuff_cnt_next = RUN_MAX;
                    is_stuff_next = 1'b0;
                end
                else begin
                    stuff_cnt_next = stuff_cnt + 3'd1;
                    // run reaches five with this bit, next slot is stuffed
                    is_stuff_next = (stuff_cnt == (RUN_MAX - 3'd1));
                end
            end
            else begin
                // level changed, new run. A correct stuff bit lands here too.
                stuff_cnt_next = 3'd1;
                is_stuff_next = 1'b0;
            end
        end
        else begin
            stuff_cnt_next = stuff_cnt;
            signal_last_next = signal_last;
            is_stuff_next = is_stuff;
        end
    end

    always @(posedge can_clk or negedge rst_n) begin
        if (!rst_n) begin
            stuff_cnt <= 3'd1;
            signal_last <= DOMINANT;
            is_stuff <= 1'b0;
        end
        else begin
            stuff_cnt <= stuff_cnt_next;
            signal_last <= signal_last_next;
            is_stuff <= is_stuff_next;
        end
    end

    assign is_stuff_bit = is_stuff;

    // a stuff bit is the complement of the run it ends
    assign stuff_value = ~signal_last;

    // a stuff slot whose bit did not change is the sixth equal bit
    assign stuff_error = bit_valid & stuff_en & is_stuff & same_level;

endmodule
