// class basic_can_seq extends uvm_sequence #(can_seq_item);

//   `uvm_object_utils(basic_can_seq)

//   function new(string name = "");
//     super.new(name);
//   endfunction
  
//   task body();
//     `uvm_do(req);
//   endtask
  
// endclass

class basic_can_seq extends uvm_sequence #(can_seq_item);
  `uvm_object_utils(basic_can_seq)
  
  function new(string name = "");
    super.new(name);
  endfunction

  task body();
    can_seq_item req;
    req = can_seq_item::type_id::create("req");
    start_item(req);
    req.is_extended = 1'b0;
    req.is_remote   = 1'b0;
    req.can_id      = 29'h2F8;
    req.dlc         = 4'd2;
    req.data = new[2];
    req.data[0] = 8'hAB;
    req.data[1] = 8'hCD;
    finish_item(req);
  endtask
endclass
