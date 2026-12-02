class apb_base_sequence extends uvm_sequence #(apb_seq_item);

  `uvm_object_utils(apb_base_sequence)

  function new(string name = "apb_base_sequence");
    super.new(name);
  endfunction

  // --------------------------------
  // Variables
  // --------------------------------
  uvm_status_e status;
  uvm_reg_data_t rdata_dv;
  uvm_reg_data_t rdata_mv;
  uvm_reg_data_t read_data;
  uvm_reg_data_t wrt_data;

  reg_block reg_blk;


  // ================================================
  // FRONTDOOR OPERATION
  // ================================================
  task operation_fd(uvm_reg rg, uvm_reg_data_t wr_data, string name);

    $display("----------------------------------------------");
    $display("FRONTDOOR OPERATION: %s", name);
    $display("----------------------------------------------");
    // Initial desired and mirrored values
    rdata_dv = rg.get();
    rdata_mv = rg.get_mirrored_value();
    `uvm_info("FD",$sformatf("[%s] Initial Desired=0x%02h Mirror=0x%02h",name, rdata_dv, rdata_mv),UVM_LOW)

    // --------------------------------
    // FRONTDOOR WRITE
    // --------------------------------
    rg.write(status, wr_data, UVM_FRONTDOOR);
    if (status != UVM_IS_OK)
      `uvm_error("FD_WRITE",$sformatf("[%s] Frontdoor write failed", name))

    // After write
    rdata_dv = rg.get();
    rdata_mv = rg.get_mirrored_value();

    `uvm_info("FD",$sformatf("[%s] After Write Desired=0x%02h Mirror=0x%02h", name, rdata_dv, rdata_mv),UVM_LOW)

    // --------------------------------
    // FRONTDOOR READ
    // --------------------------------
    rg.read(status, read_data, UVM_FRONTDOOR);
    if (status != UVM_IS_OK)
      `uvm_error("FD_READ",$sformatf("[%s] Frontdoor read failed", name))

    // After read
    rdata_dv = rg.get();
    rdata_mv = rg.get_mirrored_value();
    `uvm_info("FD",$sformatf("[%s] Read Data=0x%02h Desired=0x%02h Mirror=0x%02h",name, read_data, rdata_dv, rdata_mv),UVM_LOW)
    // --------------------------------
    // COMPARE
    // --------------------------------
    if (read_data !== wr_data) begin
      `uvm_error("FD_MISMATCH",$sformatf("[%s] FAIL: Expected=0x%02h Actual=0x%02h",name, wr_data, read_data))
    end
    else begin
      `uvm_info("FD_MATCH",$sformatf("[%s] PASS: Expected=0x%02h Actual=0x%02h",name, wr_data, read_data),UVM_LOW)
    end
  endtask

  // ================================================
  // BACKDOOR OPERATION
  // ================================================
  task operation_bd(uvm_reg rg,uvm_reg_data_t wr_data,string name);

    $display("----------------------------------------------");
    $display("BACKDOOR OPERATION: %s", name);
    $display("----------------------------------------------");

    // Initial desired and mirrored values
    rdata_dv = rg.get();
    rdata_mv = rg.get_mirrored_value();

    `uvm_info("BD",
      $sformatf("[%s] Initial Desired=0x%02h Mirror=0x%02h",name, rdata_dv, rdata_mv),UVM_LOW)


    // --------------------------------
    // BACKDOOR WRITE
    // --------------------------------
    rg.write(status, wr_data, UVM_BACKDOOR);

    if (status != UVM_IS_OK)
      `uvm_error("BD_WRITE",
        $sformatf("[%s] Backdoor write failed", name))


    // After write
    rdata_dv = rg.get();
    rdata_mv = rg.get_mirrored_value();
    `uvm_info("BD",$sformatf("[%s] After Write Desired=0x%02h Mirror=0x%02h", name, rdata_dv, rdata_mv),UVM_LOW)

    // --------------------------------
    // BACKDOOR READ
    // --------------------------------
    rg.read(status, read_data, UVM_BACKDOOR);
    if (status != UVM_IS_OK)
      `uvm_error("BD_READ",$sformatf("[%s] Backdoor read failed", name))
    // After read
    rdata_dv = rg.get();
    rdata_mv = rg.get_mirrored_value();
    `uvm_info("BD",$sformatf("[%s] Read Data=0x%02h Desired=%0h Mirror=0x%02h",name, read_data, rdata_dv, rdata_mv),UVM_LOW)
    // --------------------------------
    // COMPARE
    // --------------------------------
    if (read_data !== wr_data) begin
      `uvm_error("BD_MISMATCH",$sformatf("[%s] FAIL: Expected=0x%02h Actual=0x%02h",name, wr_data, read_data))
    end
    else begin
      `uvm_info("BD_MATCH",$sformatf("[%s] PASS: Expected=0x%02h Actual=0x%02h",name, wr_data, read_data),UVM_LOW)
    end
  endtask


endclass


//------------------------------------------
class basic_apb_seq extends apb_base_sequence;

  `uvm_object_utils(basic_apb_seq)

  // --------------------------------
  // Variables
  // --------------------------------
  uvm_reg_data_t txok_data;
  int timeout_count;
  uvm_reg_data_t rdata;


  // --------------------------------
  // Constructor
  // --------------------------------
  function new(string name = "basic_apb_seq");
    super.new(name);
  endfunction


  // ================================================
  // BODY
  // ================================================
  task body();

    // --------------------------------
    // Check register block handle
    // --------------------------------
    if (reg_blk == null)
      `uvm_fatal("RAL_NULL", "Register block handle is NULL")


    // --------------------------------
    // TXB_ID
    // --------------------------------
//     if (!std::randomize(wrt_data) with { wrt_data inside {[32'h1000 : 32'hFFFF]}; })
//       `uvm_fatal("RAND", "TXB_ID randomization failed")
      wrt_data=32'h5B00_0000;
    `uvm_info("TXB_ID", $sformatf("TXB_ID = 0x%02h",wrt_data), UVM_LOW)
      operation_fd(reg_blk.txb_id, wrt_data, "TXB_ID");


    // --------------------------------
    // TXB_DLC
    // DLC = 1 to 8
    // Field is [31:28]
    // --------------------------------
      if (!std::randomize(wrt_data) with {wrt_data inside {32'h00000000,32'h10000000,32'h20000000,
        32'h30000000,32'h40000000, 32'h50000000,32'h60000000,32'h70000000,32'h80000000};})
      `uvm_fatal("RAND", "TXB_DLC randomization failed")
        `uvm_info("TXB_DLC", $sformatf("TXB_DLC = %0h", wrt_data), UVM_LOW)
        operation_fd(reg_blk.txb_dlc, wrt_data, "TXB_DLC");

    // --------------------------------
    // TXB_DW1
    // --------------------------------
//     if (!std::randomize(wrt_data) with { wrt_data inside {[32'h1000 : 32'hFFFF]}; })
//       `uvm_fatal("RAND", "TXB_DW1 randomization failed")
      wrt_data=32'h6778_0000;
    `uvm_info("TXB_DW1", $sformatf("TXB_DW1 = 0x%02h", wrt_data), UVM_LOW)
    operation_fd(reg_blk.txb_dw1, wrt_data, "TXB_DW1");


    // --------------------------------
    // TXB_DW2
    // --------------------------------
    if (!std::randomize(wrt_data) with { wrt_data inside {[32'h1000 : 32'hFFFF]}; })
      `uvm_fatal("RAND", "TXB_DW2 randomization failed")

      `uvm_info("TXB_DW2", $sformatf("TXB_DW2 = 0x%02h",wrt_data), UVM_LOW)
      operation_fd(reg_blk.txb_dw2, wrt_data, "TXB_DW2");


//     // ================================================
//     // TX REQUEST
//     // ================================================

    // --------------------------------
    // Clear previous TXOK
    // ISR.TXOK is W1C
    // --------------------------------
    $display("----------------------------------------------");
    $display("CLEAR TXOK");
    $display("----------------------------------------------");
    reg_blk.isr.write(status, 1, UVM_FRONTDOOR);
    if (status != UVM_IS_OK)
      `uvm_error("ISR", "Failed to clear TXOK")
      
    //-----------------------------------
    // clear INIT filed to start the bus
    //-----------------------------------
      `uvm_info("CTRL_INIT", $sformatf("CTRL_INIT = 0x%02h",1), UVM_LOW)
    operation_fd(reg_blk.ctrl,0,"CTRL_INIT");

    // --------------------------------
    // Send TX request
    // --------------------------------
    $display("----------------------------------------------");
    $display("TX REQUEST");
    $display("----------------------------------------------");
    reg_blk.cmd.write(status, 1, UVM_FRONTDOOR);
    reg_blk.cmd.read(status, rdata, UVM_FRONTDOOR);    
    
  endtask

endclass
