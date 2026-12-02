
class can_driver extends uvm_driver #(can_seq_item);

  `uvm_component_utils(can_driver)

  virtual can_if vif;
  can_seq_item req;

  localparam int BIT_TIME_CLKS     = 32;
  localparam int SAMPLE_POINT_CLKS = 28;

  bit arbitration_lost;

  // Destuffing state
  bit previous_bit;
  int consecutive_count;

  function new(string name = "can_driver", uvm_component parent = null);
    super.new(name, parent);
  endfunction
  // ------------------------------------------------
  // BUILD PHASE
  // ------------------------------------------------
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);

    if (!uvm_config_db#(virtual can_if)::get(
          this, "", "vif", vif))
      `uvm_fatal("CAN_DRV", "Virtual interface not found")

  endfunction
  // ------------------------------------------------
  // RUN PHASE
  // ------------------------------------------------
  task run_phase(uvm_phase phase);

    repeat (2) @(posedge vif.can_clk);

    // Initially release the CAN bus
    vif.tb_node = 1'b1;

    forever begin

      seq_item_port.get_next_item(req);
      arbitration_lost = 1'b0;
      `uvm_info("CAN_DRV", $sformatf("External node transmitting ID = 0x%0h",req.can_id[10:0]),UVM_MEDIUM)
      // Wait for DUT SOF
      wait (vif.can_rx == 1'b0);
      // Initialize stuff-bit tracking.
      // SOF is dominant.
      previous_bit = 1'b0;
      consecutive_count = 1;

      // Send SOF
      drive_bit(1'b0, 1'b0);

      // Send standard 11-bit ID, MSB first
      for (int i = 10; i >= 0; i--) begin

        drive_bit(req.can_id[i], 1'b1);

        if (arbitration_lost)
          break;

      end

      if (arbitration_lost) begin

        `uvm_info("CAN_DRV",
                  "Testbench node lost arbitration",
                  UVM_MEDIUM)

        // Release bus and become receiver
        vif.tb_node = 1'b1;

        `uvm_info("CAN_DRV",
                  "Bus released. Receiving DUT frame",
                  UVM_MEDIUM)

        // Receive remaining frame and send ACK
        receive_and_ack_frame();

        // Wait until frame completion and intermission
        wait_for_idle();

      end

      seq_item_port.item_done();

    end

  endtask


  // ------------------------------------------------
  // DRIVE ONE BIT AND CHECK ARBITRATION
  // ------------------------------------------------

  task drive_bit(input bit tx_bit,
                 input bit check_arbitration);

    bit sampled_bus;

    @(negedge vif.can_clk);

    vif.tb_node = tx_bit;

    repeat (SAMPLE_POINT_CLKS)
      @(posedge vif.can_clk);

    sampled_bus = vif.can_rx;

    // Recessive sent, dominant observed
    if (check_arbitration &&
        (tx_bit == 1'b1) &&
        (sampled_bus == 1'b0)) begin

      arbitration_lost = 1'b1;

      // Release bus immediately
      vif.tb_node = 1'b1;

    end

    // Complete remaining bit time
    repeat (BIT_TIME_CLKS - SAMPLE_POINT_CLKS)
      @(posedge vif.can_clk);

  endtask


  // ------------------------------------------------
  // SAMPLE ONE RAW BUS BIT
  // ------------------------------------------------

  task sample_bus_bit(output bit sampled_bit);

    @(negedge vif.can_clk);

    repeat (SAMPLE_POINT_CLKS)
      @(posedge vif.can_clk);

    sampled_bit = vif.can_rx;

    repeat (BIT_TIME_CLKS - SAMPLE_POINT_CLKS)
      @(posedge vif.can_clk);

  endtask


  // ------------------------------------------------
  // RECEIVE ONE DESTUFFED BIT
  // ------------------------------------------------

  task receive_destuffed_bit(output bit received_bit);

    bit stuff_bit;

    // After five consecutive equal bits,
    // the next physical bit must be a stuff bit.
    if (consecutive_count == 5) begin

      sample_bus_bit(stuff_bit);

      if (stuff_bit == previous_bit) begin

        `uvm_error("CAN_DRV",
                   "Stuff error detected while receiving DUT frame")

      end

      // Stuff bit is opposite to previous bit
      previous_bit = stuff_bit;
      consecutive_count = 1;

    end

    // Now receive actual data bit
    sample_bus_bit(received_bit);

    if (received_bit == previous_bit)
      consecutive_count++;
    else
      consecutive_count = 1;

    previous_bit = received_bit;

  endtask


  // ------------------------------------------------
  // RECEIVE REMAINING DUT FRAME AND SEND ACK
  // ------------------------------------------------

  task receive_and_ack_frame();

    bit received_bit;
    bit [3:0] dut_dlc;

    // ---------------------------------------------
    // Remaining 5 ID bits
    // ---------------------------------------------

    for (int i = 0; i < 5; i++) begin

      receive_destuffed_bit(received_bit);

    end

    // ---------------------------------------------
    // RTR, IDE and R0
    // ---------------------------------------------

    repeat (3) begin

      receive_destuffed_bit(received_bit);

    end

    // ---------------------------------------------
    // DLC
    // ---------------------------------------------

    dut_dlc = 4'b0000;

    for (int i = 3; i >= 0; i--) begin
      receive_destuffed_bit(received_bit);
      dut_dlc[i] = received_bit;
    end
    `uvm_info("CAN_DRV", $sformatf("Received DUT DLC = %0d", dut_dlc),UVM_MEDIUM)
    // ---------------------------------------------
    // DATA FIELD
    // ---------------------------------------------

    for (int i = 0; i < (dut_dlc * 8); i++) begin

      receive_destuffed_bit(received_bit);

    end

    // ---------------------------------------------
    // CRC SEQUENCE (15 bits)
    // ---------------------------------------------

    for (int i = 0; i < 15; i++) begin

      receive_destuffed_bit(received_bit);

    end

    // If the final CRC bit completes a run of five,
    // consume the pending stuff bit before CRC delimiter.
    if (consecutive_count == 5) begin

      sample_bus_bit(received_bit);

      if (received_bit == previous_bit) begin
        `uvm_error("CAN_DRV", "Invalid stuff bit after CRC sequence")

      end

      previous_bit = received_bit;
      consecutive_count = 1;

    end

    // ---------------------------------------------
    // CRC DELIMITER (not stuffed)
    // ---------------------------------------------

    sample_bus_bit(received_bit);

    if (received_bit != 1'b1) begin

      `uvm_error("CAN_DRV",
                 "CRC delimiter is not recessive")

    end

    `uvm_info("CAN_DRV",
              "Received CRC delimiter",
              UVM_MEDIUM)

    // ---------------------------------------------
    // ACK SLOT
    // ---------------------------------------------

    send_ack();

  endtask


  // ------------------------------------------------
  // SEND DOMINANT ACK
  // ------------------------------------------------

  task send_ack();

    bit sampled_bus;

    // ACK slot starts at the next CAN bit boundary
    @(negedge vif.can_clk);

    // Dominant ACK
    vif.tb_node = 1'b0;

    // Sample ACK slot
    repeat (SAMPLE_POINT_CLKS)
      @(posedge vif.can_clk);

    sampled_bus = vif.can_rx;

    if (sampled_bus == 1'b0) begin

      `uvm_info("CAN_DRV",
                "ACK successfully driven: ACK slot = 0",
                UVM_MEDIUM)

    end
    else begin

      `uvm_error("CAN_DRV","ACK slot did not become dominant")

    end

    // Complete ACK bit time
    repeat (BIT_TIME_CLKS - SAMPLE_POINT_CLKS)
      @(posedge vif.can_clk);
    // Release bus for ACK delimiter, EOF and intermission
    @(negedge vif.can_clk);
    vif.tb_node = 1'b1;
  endtask


  // ------------------------------------------------
  // WAIT FOR 11 RECESSIVE BIT TIMES
  // ACK delimiter + EOF (7) + intermission (3)
  // ------------------------------------------------
  task wait_for_idle();

    bit sampled_bit;
    int recessive_count;

    recessive_count = 0;

    for (int i = 0; i < 1000; i++) begin

      sample_bus_bit(sampled_bit);

      if (sampled_bit == 1'b1)
        recessive_count++;
      else
        recessive_count = 0;

      if (recessive_count == 11)
        break;

    end
    if (recessive_count == 11) begin
      `uvm_info("CAN_DRV", "Frame completed. 11 recessive bits observed", UVM_MEDIUM)

    end
    else begin
      `uvm_error("CAN_DRV","Timeout waiting for frame completion")
    end
    vif.tb_node = 1'b1;
  endtask

endclass
