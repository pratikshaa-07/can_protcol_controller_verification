class adapter extends uvm_reg_adapter;

  `uvm_object_utils(adapter)

  function new(string name = "adapter");
    super.new(name);
  endfunction

  virtual function uvm_sequence_item reg2bus(const ref uvm_reg_bus_op rw);
    apb_seq_item item;

    item = apb_seq_item::type_id::create("item");

    item.paddr  = rw.addr;
    item.pwrite = (rw.kind == UVM_WRITE);
    item.pwdata = rw.data;
    item.pstrb  = 4'b1111;

    return item;
  endfunction

  virtual function void bus2reg(uvm_sequence_item bus_item, ref uvm_reg_bus_op rw);
    apb_seq_item item;

    if (!$cast(item, bus_item))
      `uvm_fatal("ADAPTER", "Failed to cast bus_item")

    rw.kind   = item.pwrite ? UVM_WRITE : UVM_READ;
    rw.addr   = item.paddr;
    rw.data   = item.pwrite ? item.pwdata : item.prdata;
//     rw.status = item.pslverr ? UVM_NOT_OK : UVM_IS_OK;

  endfunction

endclass
