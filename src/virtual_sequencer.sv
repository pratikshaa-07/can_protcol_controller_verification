class virtual_sequencer extends uvm_sequencer #(uvm_sequence_item);

  `uvm_component_utils(virtual_sequencer)

  apb_sequencer apb_seqr;
  can_sequencer can_seqr;

  reg_block reg_blk;

  function new(string name = "", uvm_component parent);
    super.new(name, parent);
  endfunction

endclass
