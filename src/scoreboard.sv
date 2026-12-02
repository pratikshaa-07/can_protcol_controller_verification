class scoreboard extends uvm_scoreboard;

  `uvm_component_utils(scoreboard)

  uvm_tlm_analysis_fifo #(apb_seq_item) apb_active_fifo;

  uvm_tlm_analysis_fifo #(can_seq_item) can_active_fifo;
  uvm_tlm_analysis_fifo #(can_seq_item) can_passive_fifo;

   // Reference register model
  bit [31:0] txb_id;
  bit [31:0] txb_dlc;
  bit [31:0] txb_dw1;
  bit [31:0] txb_dw2;


  // Expected CAN transaction queue
  can_seq_item expected_tx_queue[$];


  // Register addresses
  localparam bit [7:0] TXB_ID_ADDR  = 8'h30;
  localparam bit [7:0] TXB_DLC_ADDR = 8'h34;
  localparam bit [7:0] TXB_DW1_ADDR = 8'h38;
  localparam bit [7:0] TXB_DW2_ADDR = 8'h3C;
  localparam bit [7:0] CMD_ADDR     = 8'h0C;
  
  function new(string name = "scoreboard",uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);

    apb_active_fifo = new("apb_active_fifo", this);

    can_active_fifo = new("can_active_fifo", this);
    can_passive_fifo = new("can_passive_fifo", this);
  endfunction
  
 // ------------------------------------------------
  // RUN PHASE
  // ------------------------------------------------

  task run_phase(uvm_phase phase);
    fork
      process_apb_transactions();
      // We will add this task in the next step
      // process_can_passive_transactions();
    join

  endtask


  // ------------------------------------------------
  // PROCESS APB TRANSACTIONS
  // ------------------------------------------------
  task process_apb_transactions();
    apb_seq_item apb_tr;
    forever begin
      // Get APB transaction from FIFO
      apb_active_fifo.get(apb_tr);
      // Process only write transactions
      if (apb_tr.pwrite == 1'b1) begin
        case (apb_tr.paddr)
          TXB_ID_ADDR: begin
            txb_id = apb_tr.pwdata;
            `uvm_info("SCB",$sformatf("TXB_ID updated = 0x%08h",txb_id),UVM_MEDIUM)
          end
          TXB_DLC_ADDR: begin
            txb_dlc = apb_tr.pwdata;
            `uvm_info("SCB",$sformatf("TXB_DLC updated = 0x%08h",txb_dlc),UVM_MEDIUM)
          end
          TXB_DW1_ADDR: begin
            txb_dw1 = apb_tr.pwdata;
            `uvm_info("SCB", $sformatf("TXB_DW1 updated = 0x%08h",txb_dw1),UVM_MEDIUM)
          end
          TXB_DW2_ADDR: begin
            txb_dw2 = apb_tr.pwdata;
            `uvm_info("SCB",$sformatf("TXB_DW2 updated = 0x%08h",txb_dw2),UVM_MEDIUM)
          end
          CMD_ADDR: begin
            // Check TX request bit
            if (apb_tr.pwdata[0] == 1'b1) begin
              `uvm_info("SCB","TX request received", UVM_MEDIUM)
              construct_expected_tx();
            end
          end
          default: begin
            // Other register writes are ignored for now
          end
        endcase
      end
    end
  endtask

  // ------------------------------------------------
  // CONSTRUCT EXPECTED CAN TRANSACTION
  // ------------------------------------------------

  task construct_expected_tx();
    can_seq_item expected_tx;
    int dlc_value;
    expected_tx = can_seq_item::type_id::create("expected_tx");
    // Standard CAN data frame
    expected_tx.is_extended = 1'b0;
    expected_tx.is_remote   = 1'b0;
    // Extract 11-bit CAN ID
    expected_tx.can_id = {18'b0, txb_id[31:21]};
    // Extract DLC
    dlc_value = txb_dlc[31:28];
    if (dlc_value > 8) begin
      `uvm_error("SCB",$sformatf("Invalid DLC value = %0d",dlc_value))
      return;
    end
    expected_tx.dlc = dlc_value;
    // Allocate data array
    expected_tx.data = new[dlc_value];
    // Extract data bytes
    for (int i = 0; i < dlc_value; i++) begin
      if (i < 4)
        expected_tx.data[i] =txb_dw1[31 - (i*8) -: 8];
      else
        expected_tx.data[i] =txb_dw2[31 - ((i-4)*8) -: 8];
    end
    // Push expected transaction into queue
    expected_tx_queue.push_back(expected_tx);
    // Display expected transaction
    `uvm_info("SCB",$sformatf("Expected CAN frame created: ID=0x%0h DLC=%0d",expected_tx.can_id,expected_tx.dlc),UVM_MEDIUM)
    foreach (expected_tx.data[i]) begin
      `uvm_info("SCB", $sformatf("Expected DATA[%0d] = 0x%02h", i, expected_tx.data[i]),UVM_MEDIUM)
    end
  endtask

endclass
