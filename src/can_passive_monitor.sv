class can_passive_monitor extends uvm_monitor;

  `uvm_component_utils(can_passive_monitor)

  virtual can_if vif;

  uvm_analysis_port #(can_seq_item) can_port;

  can_seq_item item;

  bit last_bit;
  int same_count;

  // BTR configuration
  localparam int BIT_TIME_CLKS     = 32;
  localparam int SAMPLE_POINT_CLKS = 28;


  // --------------------------------
  // Constructor
  // --------------------------------

  function new(string name = "can_passive_monitor",
               uvm_component parent = null);
    super.new(name, parent);
  endfunction


  // --------------------------------
  // Build Phase
  // --------------------------------

  function void build_phase(uvm_phase phase);

    super.build_phase(phase);

    if (!uvm_config_db#(virtual can_if)::get(
          this, "", "vif", vif))
      `uvm_fatal("CAN_PASSIVE_MON",
                 "Virtual interface not found")

    can_port = new("can_port", this);

  endfunction


  // --------------------------------
  // Run Phase
  // --------------------------------

  task run_phase(uvm_phase phase);
    repeat (3) @(posedge vif.can_clk);
    forever begin
      @(negedge vif.can_rx);
      item = can_seq_item::type_id::create("item");
      item.got_frame = 1'b1;
      `uvm_info("CAN_MON","SOF DETECTED", UVM_LOW)
      capture();
      can_port.write(item);
    end
  endtask
  
//     task run_phase(uvm_phase phase);
//     repeat(3)@(vif.can_clk);
//     forever begin
//       if (vif.can_rx == 1'b0) begin
//         item = can_seq_item::type_id::create("item");
//         `uvm_info("CAN_MON", "SOF DETECTED", UVM_LOW)
//         item.got_frame=1;
//         capture();
//       end
//       else begin
//         item = can_seq_item::type_id::create("item");
//         item.vals = vif.can_tx;
//         item.got_frame=0;
//         //`uvm_info("CAN_MON",$sformatf("CAN_RX=%0b",item.vals),UVM_LOW)
//       end
//       can_port.write(item);
//       @(posedge vif.can_clk);
//     end
//   endtask

  // --------------------------------
  // Capture CAN Frame
  // --------------------------------

  task capture();
    bit b;
    bit [10:0] base;
    bit [17:0] extended_id;
    bit [3:0] dlc;
    bit [14:0] crc;
    bit first_control;
    bit r1;
    // --------------------------------
    // Capture SOF
    // --------------------------------
    repeat (SAMPLE_POINT_CLKS)
      @(posedge vif.can_clk);
    item.sof = vif.can_rx;
    $display("SOF captured = %b", item.sof);
    if (item.sof != 1'b0) begin
      `uvm_error("CAN_MON", "Invalid SOF")
      return;
    end
    // Initialize stuff-bit tracking
    last_bit   = 1'b0;
    same_count = 1;
    // --------------------------------
    // Capture 11-bit Base ID
    // --------------------------------
    for (int i = 10; i >= 0; i--) begin
      get_destuffed_bit(b);
      base[i] = b;
    end
    item.base_id = base;
    $display("Base ID captured = 0x%03h", base);
    // --------------------------------
    // Capture RTR / SRR
    // --------------------------------
    get_destuffed_bit(first_control);
    // --------------------------------
    // Capture IDE
    // --------------------------------
    get_destuffed_bit(item.ide);
    $display("IDE captured = %0b", item.ide);
    // --------------------------------
    // Standard / Extended Frame
    // --------------------------------

    if (item.ide == 1'b0) begin
      // Standard frame
      item.rtr = first_control;
      item.can_id = {18'b0, base};
      // Capture R0
      get_destuffed_bit(item.r0);
      $display("RTR captured = %0b", item.rtr);
      $display("R0 captured = %0b", item.r0);
    end
    else begin
      // Extended frame
      // First control bit was SRR
      // Capture 18-bit Extended ID
      for (int i = 17; i >= 0; i--) begin
        get_destuffed_bit(b);
        extended_id[i] = b;
      end
      item.can_id = {base, extended_id};
      // Capture actual RTR
      get_destuffed_bit(item.rtr);
      // Capture R1
      get_destuffed_bit(r1);
      // Capture R0
      get_destuffed_bit(item.r0);
      $display("Extended ID captured = 0x%05h",extended_id);
      $display("RTR captured = %0b", item.rtr);
      $display("R1 captured = %0b", r1);
      $display("R0 captured = %0b", item.r0);
    end
    // --------------------------------
    // Capture DLC
    // --------------------------------

    for (int i = 3; i >= 0; i--) begin
      get_destuffed_bit(b);
      dlc[i] = b;
    end
    item.dlc = dlc;
    $display("DLC captured = %0d (0x%0h)",dlc, dlc);
    // --------------------------------
    // Capture Data Field
    // --------------------------------
    if (item.rtr == 1'b0) begin
      item.data = new[item.dlc];
      for (int i = 0; i < item.dlc; i++) begin
        for (int j = 7; j >= 0; j--) begin
          get_destuffed_bit(b);
          item.data[i][j] = b;
        end
        $display("Data byte[%0d] captured = 0x%02h",i,item.data[i]);
      end
    end
    // --------------------------------
    // Capture CRC Sequence
    // --------------------------------
    for (int i = 14; i >= 0; i--) begin
      get_destuffed_bit(b);
      crc[i] = b;
    end
    item.crc = crc;
    $display("CRC captured = 0x%04h", crc);
    // --------------------------------
    // Capture CRC Delimiter
    // --------------------------------
    sample_raw_bit(item.crc_delim);
    $display("CRC Delimiter captured = %0b",item.crc_delim);
    // CRC delimiter must be recessive
    if (item.crc_delim == 1'b0) begin
      `uvm_error("CAN_MON","CRC delimiter form error")
      error_path();
      capture_intermission();
      return;
    end
    // --------------------------------
    // Capture ACK Slot
    // --------------------------------
    sample_raw_bit(item.ack_slot);
    $display("ACK Slot captured = %0b", item.ack_slot);
    // --------------------------------
    // ACK Error
    // --------------------------------

//     if (item.ack_slot == 1'b1) begin
//       `uvm_error("CAN_MON","ACK error: ACK slot is recessive")
//       // Capture ACK delimiter position
//       sample_raw_bit(item.ack_delim);
//       $display("ACK Delimiter captured = %0b",item.ack_delim);
//       error_path();
//       capture_intermission();
//       return;
//     end
    if (item.ack_slot == 1'b1) begin
      `uvm_error("CAN_MON","ACK error: ACK slot is recessive")
      error_path();
      capture_intermission();
      return;
    end
    // --------------------------------
    // Capture ACK Delimiter
    // --------------------------------
    sample_raw_bit(item.ack_delim);
    $display("ACK Delimiter captured = %0b",item.ack_delim);
    // --------------------------------
    // ACK Delimiter Form Error
    // --------------------------------
    if (item.ack_delim == 1'b0) begin
      `uvm_error("CAN_MON","ACK delimiter form error")
      error_path();
      capture_intermission();
      return;
    end
    // --------------------------------
    // Normal Path
    // --------------------------------
    capture_normal_path();
  endtask

  // --------------------------------
  // Sample Raw CAN Bit
  // --------------------------------
  task sample_raw_bit(output bit b);
    repeat (BIT_TIME_CLKS)
      @(posedge vif.can_clk);
    b = vif.can_rx;
  endtask

  // --------------------------------
  // Get Destuffed CAN Bit
  // --------------------------------

  task get_destuffed_bit(output bit b);
    bit stuff_bit;
    // After 5 consecutive equal bits,
    // the next raw bit must be a stuff bit
    if (same_count == 5) begin
      sample_raw_bit(stuff_bit);
      if (stuff_bit == last_bit) begin
        item.stuff_error = 1'b1;
        `uvm_error("CAN_MON","Invalid stuff bit detected")
      end
      last_bit   = stuff_bit;
      same_count = 1;
    end
    // Capture actual data bit
    sample_raw_bit(b);
    if (b == last_bit) begin
      same_count++;
    end
    else begin
      last_bit   = b;
      same_count = 1;
    end
  endtask


  // --------------------------------
  // Error Path
  // Error Flag -> Error Delimiter
  // --------------------------------

  task error_path();
    bit [5:0] error_flag;
    bit [7:0] error_delimiter;
    // Capture Error Flag
    for (int i = 5; i >= 0; i--) begin
      sample_raw_bit(error_flag[i]);
    end
    item.error_flag = error_flag;
    $display("Error Flag captured = %b",error_flag);
    // Capture Error Delimiter
    for (int i = 7; i >= 0; i--) begin
      sample_raw_bit(error_delimiter[i]);
    end
    item.error_delim = error_delimiter;
    $display("Error Delimiter captured = %b",error_delimiter);
  endtask

  // --------------------------------
  // Normal Path
  // EOF -> Intermission
  // --------------------------------

  task capture_normal_path();
    bit [6:0] eof;
    // Capture EOF (7 recessive bits)
    for (int i = 6; i >= 0; i--) begin
      sample_raw_bit(eof[i]);
    end
    item.eof = eof;
    $display("EOF captured = %b", eof);
    // Capture Intermission
    capture_intermission();
  endtask

  // --------------------------------
  // Intermission
  // --------------------------------

  task capture_intermission();
    bit [2:0] intermission;
    for (int i = 2; i >= 0; i--) begin
      sample_raw_bit(intermission[i]);
    end
    item.intermission = intermission;
    $display("Intermission captured = %b",intermission);
  endtask


endclass
