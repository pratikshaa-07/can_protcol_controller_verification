class virtual_sequence extends uvm_sequence #(uvm_sequence_item);

  `uvm_object_utils(virtual_sequence)
  `uvm_declare_p_sequencer(virtual_sequencer)

  basic_apb_seq apb_seq1;
  basic_can_seq can_seq1;

  function new(string name = "virtual_sequence");
    super.new(name);
  endfunction

  virtual task body();
    apb_seq1 = basic_apb_seq::type_id::create("apb_seq1");
    can_seq1 = basic_can_seq::type_id::create("can_seq1");
    
    apb_seq1.reg_blk = p_sequencer.reg_blk;
    apb_seq1.start(p_sequencer.apb_seqr);
    can_seq1.start(p_sequencer.can_seqr);
  endtask

endclass
