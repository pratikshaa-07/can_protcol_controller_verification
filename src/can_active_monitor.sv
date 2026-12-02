class can_active_monitor extends uvm_monitor;

  `uvm_component_utils(can_active_monitor)

  virtual can_if vif;
  bit got_sof;
  can_seq_item req;
  uvm_analysis_port #(can_seq_item) can_port;
  
  function new(string name = "can_active_monitor", uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual can_if)::get(this, "", "vif", vif))
      `uvm_fatal("CAN_ACTIVE_MON", "Virtual interface not found")
      can_port = new("can_port", this);
  endfunction

 task run_phase(uvm_phase phase);
//    if(vif.can_rx== 1'b0);
//    `uvm_info("CAN_MON", "DOMINANT BIT DETECTED!", UVM_LOW)
   forever begin
    //wait(vif.can_rx == 1'b0);
     req=can_seq_item::type_id::create("req");
//     `uvm_info("CAN_MON", $sformatf("can_tx=%b can_rx=%b", vif.can_tx, vif.can_rx), UVM_LOW)
    @(vif.can_clk);
  end
  endtask

    
endclass
