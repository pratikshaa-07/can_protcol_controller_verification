class can_seq_item extends uvm_sequence_item;

  `uvm_object_utils(can_seq_item)

  // --------------------------------
  // CAN Frame Fields
  // --------------------------------
  bit             got_frame;
  bit             vals;
  
  bit             sof;
  rand bit        is_extended;
  rand bit        is_remote;
  rand bit [28:0] can_id;
  rand bit [3:0]  dlc;
  rand bit [7:0]  data[];

  // --------------------------------
  // Identifier Fields
  // --------------------------------
  bit [10:0] base_id;
  bit [17:0] ext_id;
  bit        rtr;
  bit        ide;
  bit        r0;
  bit        r1;

  // --------------------------------
  // CRC and ACK Fields
  // --------------------------------
  bit [14:0] crc;
  bit        crc_delim;
  bit        ack_slot;
  bit        ack_delim;

  // --------------------------------
  // Frame End
  // --------------------------------
  bit [6:0] eof;

  // --------------------------------
  // Error Information
  // --------------------------------
  bit [5:0] error_flag;
  bit [7:0] error_delim;
  bit [2:0] intermission;
  
  bit crc_ok;
  bit ack_seen;
  bit stuff_error;
  bit form_error;
  bit bit_error;
  bit crc_error;
  bit ack_error;

  // --------------------------------
  // Constraints
  // --------------------------------
  constraint c_sof {
    sof == 0;
  }

  constraint c_dlc {
    dlc inside {[0:8]};
  }

  constraint c_data_size {
    if (is_remote)
      data.size() == 0;
    else
      data.size() == dlc;
  }

  constraint c_can_id {
    if (!is_extended)
      can_id inside {[0:2047]};
    else
      can_id inside {[0:536870911]};
  }

  function new(string name = "");
    super.new(name);
  endfunction

endclass
