// ISR, IER and the irq output. ISR is W1C in place. The address decode is
// in can_regfile, this block gets a write strobe per register.

`default_nettype none

module can_irq #(
    parameter integer APB_DATA_W = 32
) (
    input wire pclk,
    input wire presetn,

    input wire srst, // CTRL.SRST

    // from can_regfile
    input wire isr_wr_en,
    input wire ier_wr_en,
    input wire [APB_DATA_W-1:0] wdata,
    input wire [APB_DATA_W/8-1:0] strb,
    output wire [7:0] isr_q,
    output wire [7:0] ier_q,

    // event sources, all in pclk. Six come through the CDC layer as one
    // cycle pulses, set_rxuflw is made in can_regfile, errwrn_level is a
    // level and the edge detect is here.
    input wire set_txok,
    input wire set_rxok,
    input wire set_error,
    input wire set_bsoff,
    input wire set_arblst,
    input wire set_rxoflw,
    input wire set_rxuflw,
    input wire errwrn_level,

    output reg irq // level
);

    localparam integer BIT_TXOK = 0;
    localparam integer BIT_RXOK = 1;
    localparam integer BIT_ERROR = 2;
    localparam integer BIT_BSOFF = 3;
    localparam integer BIT_ARBLST = 4;
    localparam integer BIT_RXOFLW = 5;
    localparam integer BIT_RXUFLW = 6;
    localparam integer BIT_ERRWRN = 7;

    reg [7:0] isr_r;
    reg [7:0] ier_r;
    reg errwrn_level_r;
    integer bi;

    assign isr_q = isr_r;
    assign ier_q = ier_r;

    // ERRWRN fires on either edge of the level. Not touched by srst,
    // clearing the shadow while the level is high would invent an event.
    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            errwrn_level_r <= 1'b0;
        end
        else begin
            errwrn_level_r <= errwrn_level;
        end
    end

    wire set_errwrn = errwrn_level ^ errwrn_level_r;

    wire [7:0] isr_set;

    assign isr_set[BIT_TXOK] = set_txok;
    assign isr_set[BIT_RXOK] = set_rxok;
    assign isr_set[BIT_ERROR] = set_error;
    assign isr_set[BIT_BSOFF] = set_bsoff;
    assign isr_set[BIT_ARBLST] = set_arblst;
    assign isr_set[BIT_RXOFLW] = set_rxoflw;
    assign isr_set[BIT_RXUFLW] = set_rxuflw;
    assign isr_set[BIT_ERRWRN] = set_errwrn;

    // ISR, W1C. Hardware set beats software clear so an event is never
    // lost. Flags are kept through INIT. strb[0] so an unstrobed lane does
    // not clear anything.
    wire isr_clr_en = isr_wr_en & strb[0];

    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            isr_r <= 8'h00;
        end
        else if (srst) begin
            isr_r <= 8'h00;
        end
        else begin
            for (bi = 0; bi < 8; bi = bi + 1) begin
                if (isr_set[bi]) begin
                    isr_r[bi] <= 1'b1;
                end
                else if (isr_clr_en & wdata[bi]) begin
                    isr_r[bi] <= 1'b0;
                end
                else begin
                    isr_r[bi] <= isr_r[bi];
                end
            end
        end
    end

    // IER only masks the output, ISR bits still set with everything off
    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            ier_r <= 8'h00;
        end
        else if (srst) begin
            ier_r <= 8'h00;
        end
        else if (ier_wr_en & strb[0]) begin
            ier_r <= wdata[7:0];
        end
        else begin
            ier_r <= ier_r;
        end
    end

    // registered level output. The srst branch just saves the one cycle
    // the cleared ISR would take to get through this flop.
    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            irq <= 1'b0;
        end
        else if (srst) begin
            irq <= 1'b0;
        end
        else begin
            irq <= |(isr_r & ier_r);
        end
    end

endmodule
