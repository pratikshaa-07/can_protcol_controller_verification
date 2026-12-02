class reg_block extends uvm_reg_block;

  `uvm_object_utils(reg_block)

  // Set to 2, 3 or 4 before calling build().
  int unsigned num_filters = 2;

  // Control and status registers
  rand ctrl_reg ctrl;
  rand mode_reg mode;
  rand btr_reg  btr;
  rand cmd_reg  cmd;
  rand sr_reg   sr;
  rand ecr_reg  ecr;
  rand esr_reg  esr;
  rand isr_reg  isr;
  rand ier_reg  ier;

  // Transmit buffer registers
  rand txb_id_reg  txb_id;
  rand txb_dlc_reg txb_dlc;
  rand txb_dw1_reg txb_dw1;
  rand txb_dw2_reg txb_dw2;

  // Receive buffer registers
  rand rxb_id_reg  rxb_id;
  rand rxb_dlc_reg rxb_dlc;
  rand rxb_dw1_reg rxb_dw1;
  rand rxb_dw2_reg rxb_dw2;

  // Acceptance filter registers
  rand afr_reg   afr;
  rand afmr0_reg afmr0;
  rand afir0_reg afir0;
  rand afmr1_reg afmr1;
  rand afir1_reg afir1;
  rand afmr2_reg afmr2;
  rand afir2_reg afir2;
  rand afmr3_reg afmr3;
  rand afir3_reg afir3;

  uvm_reg_map reg_map;

  function new(string name = "reg_block");
    super.new(name, UVM_NO_COVERAGE);
  endfunction


  virtual function void build();

//     if (num_filters < 2 || num_filters > 4)
//       `uvm_fatal("RAL", "num_filters must be 2, 3 or 4")

    // Create register map
    reg_map = create_map("reg_map",'h0,4,UVM_LITTLE_ENDIAN,1);

    // --------------------------------
    // CTRL - 0x00
    // --------------------------------
    ctrl = ctrl_reg::type_id::create("ctrl");
    ctrl.configure(this);
    ctrl.build();
//     ctrl.add_hdl_path_slice("can_regfile.ctrl_init_q", 0, 1);
    ctrl.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(ctrl, 'h00, "RW");

    // --------------------------------
    // MODE - 0x04
    // --------------------------------
    mode = mode_reg::type_id::create("mode");
    mode.configure(this);
    mode.build();
//     mode.add_hdl_path_slice("can_regfile.mode_q", 0, 3);
    mode.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(mode, 'h04, "RW");

    // --------------------------------
    // BTR - 0x08
    // --------------------------------
    btr = btr_reg::type_id::create("btr");
    btr.configure(this);
    btr.build();

//     btr.add_hdl_path_slice("can_regfile.btr_brp_q",   0, 6);
//     btr.add_hdl_path_slice("can_regfile.btr_sjw_q",   6, 2);
//     btr.add_hdl_path_slice("can_regfile.btr_tseg1_q", 8, 4);
//     btr.add_hdl_path_slice("can_regfile.btr_tseg2_q", 12, 3);
//     btr.add_hdl_path_slice("can_regfile.btr_sam_q",   15, 1);

    btr.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(btr, 'h08, "RW");

    // --------------------------------
    // CMD - 0x0C
    // No storage in can_regfile
    // --------------------------------
    cmd = cmd_reg::type_id::create("cmd");
    cmd.configure(this);
    cmd.build();
    cmd.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(cmd, 'h0C, "RW");

    // --------------------------------
    // SR - 0x10
    // Status inputs, no local storage
    // --------------------------------
    sr = sr_reg::type_id::create("sr");
    sr.configure(this);
    sr.build();
    sr.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(sr, 'h10, "RO");

    // --------------------------------
    // ECR - 0x14
    // Status inputs, no local storage
    // --------------------------------
    ecr = ecr_reg::type_id::create("ecr");
    ecr.configure(this);
    ecr.build();
    ecr.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(ecr, 'h14, "RO");

    // --------------------------------
    // ESR - 0x18
    // --------------------------------
    esr = esr_reg::type_id::create("esr");
    esr.configure(this);
    esr.build();
//     esr.add_hdl_path_slice("can_regfile.esr_q", 0, 5);
    esr.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(esr, 'h18, "RW");

    // --------------------------------
    // ISR - 0x1C
    // Storage belongs to can_irq
    // --------------------------------
    isr = isr_reg::type_id::create("isr");
    isr.configure(this);
    isr.build();
    isr.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(isr, 'h1C, "RW");

    // --------------------------------
    // IER - 0x20
    // Storage belongs to can_irq
    // --------------------------------
    ier = ier_reg::type_id::create("ier");
    ier.configure(this);
    ier.build();
    ier.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(ier, 'h20, "RW");


    // --------------------------------
    // TXB_ID - 0x30
    // --------------------------------
    txb_id = txb_id_reg::type_id::create("txb_id");
    txb_id.configure(this);
    txb_id.build();
//     txb_id.add_hdl_path_slice("can_regfile.txb_id_q", 0, 32);
    txb_id.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(txb_id, 'h30, "RW");

    // --------------------------------
    // TXB_DLC - 0x34
    // --------------------------------
    txb_dlc = txb_dlc_reg::type_id::create("txb_dlc");
    txb_dlc.configure(this);
    txb_dlc.build();
//     txb_dlc.add_hdl_path_slice("can_regfile.txb_dlc_q", 28, 4);
    txb_dlc.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(txb_dlc, 'h34, "RW");

    // --------------------------------
    // TXB_DW1 - 0x38
    // --------------------------------
    txb_dw1 = txb_dw1_reg::type_id::create("txb_dw1");
    txb_dw1.configure(this);
    txb_dw1.build();
//     txb_dw1.add_hdl_path_slice("can_regfile.txb_dw1_q", 0, 32);
    txb_dw1.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(txb_dw1, 'h38, "RW");

    // --------------------------------
    // TXB_DW2 - 0x3C
    // --------------------------------
    txb_dw2 = txb_dw2_reg::type_id::create("txb_dw2");
    txb_dw2.configure(this);
    txb_dw2.build();
//     txb_dw2.add_hdl_path_slice("can_regfile.txb_dw2_q", 0, 32);
    txb_dw2.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(txb_dw2, 'h3C, "RW");


    // --------------------------------
    // RXB_ID - 0x40
    // RX FIFO window, no local storage
    // --------------------------------
    rxb_id = rxb_id_reg::type_id::create("rxb_id");
    rxb_id.configure(this);
    rxb_id.build();
    rxb_id.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(rxb_id, 'h40, "RO");

    // --------------------------------
    // RXB_DLC - 0x44
    // --------------------------------
    rxb_dlc = rxb_dlc_reg::type_id::create("rxb_dlc");
    rxb_dlc.configure(this);
    rxb_dlc.build();
    rxb_dlc.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(rxb_dlc, 'h44, "RO");

    // --------------------------------
    // RXB_DW1 - 0x48
    // --------------------------------
    rxb_dw1 = rxb_dw1_reg::type_id::create("rxb_dw1");
    rxb_dw1.configure(this);
    rxb_dw1.build();
    rxb_dw1.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(rxb_dw1, 'h48, "RO");

    // --------------------------------
    // RXB_DW2 - 0x4C
    // --------------------------------
    rxb_dw2 = rxb_dw2_reg::type_id::create("rxb_dw2");
    rxb_dw2.configure(this);
    rxb_dw2.build();
    rxb_dw2.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(rxb_dw2, 'h4C, "RO");


    // --------------------------------
    // AFR - 0x50
    // --------------------------------
    afr = afr_reg::type_id::create("afr");
    afr.configure(this);
    afr.build();
//     afr.add_hdl_path_slice("can_regfile.afr_uaf_q", 0, 2);
    afr.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(afr, 'h50, "RW");


    // --------------------------------
    // AFMR0 - 0x54
    // --------------------------------
    afmr0 = afmr0_reg::type_id::create("afmr0");
    afmr0.configure(this);
    afmr0.build();
//     afmr0.add_hdl_path_slice("can_regfile.afmr_q[0]", 0, 32);
    afmr0.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(afmr0, 'h54, "RW");

    // --------------------------------
    // AFIR0 - 0x58
    // --------------------------------
    afir0 = afir0_reg::type_id::create("afir0");
    afir0.configure(this);
    afir0.build();
//     afir0.add_hdl_path_slice("can_regfile.afir_q[0]", 0, 32);
    afir0.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(afir0, 'h58, "RW");

    // --------------------------------
    // AFMR1 - 0x5C
    // --------------------------------
    afmr1 = afmr1_reg::type_id::create("afmr1");
    afmr1.configure(this);
    afmr1.build();
//     afmr1.add_hdl_path_slice("can_regfile.afmr_q[1]", 0, 32);
    afmr1.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(afmr1, 'h5C, "RW");

    // --------------------------------
    // AFIR1 - 0x60
    // --------------------------------
    afir1 = afir1_reg::type_id::create("afir1");
    afir1.configure(this);
    afir1.build();
//     afir1.add_hdl_path_slice("can_regfile.afir_q[1]", 0, 32);
    afir1.set_coverage(UVM_CVR_FIELD_VALS);
    reg_map.add_reg(afir1, 'h60, "RW");


    // --------------------------------
    // AFMR2 - 0x64
    // --------------------------------
    if (num_filters >= 3) begin

      afmr2 = afmr2_reg::type_id::create("afmr2");
      afmr2.configure(this);
      afmr2.build();
//       afmr2.add_hdl_path_slice("can_regfile.afmr_q[2]", 0, 32);
      afmr2.set_coverage(UVM_CVR_FIELD_VALS);
      reg_map.add_reg(afmr2, 'h64, "RW");

      // AFIR2 - 0x68
      afir2 = afir2_reg::type_id::create("afir2");
      afir2.configure(this);
      afir2.build();
//       afir2.add_hdl_path_slice("can_regfile.afir_q[2]", 0, 32);
      afir2.set_coverage(UVM_CVR_FIELD_VALS);
      reg_map.add_reg(afir2, 'h68, "RW");

    end

    // --------------------------------
    // AFMR3 - 0x6C
    // --------------------------------
    if (num_filters >= 4) begin

      afmr3 = afmr3_reg::type_id::create("afmr3");
      afmr3.configure(this);
      afmr3.build();
//       afmr3.add_hdl_path_slice("can_regfile.afmr_q[3]", 0, 32);
      afmr3.set_coverage(UVM_CVR_FIELD_VALS);
      reg_map.add_reg(afmr3, 'h6C, "RW");

      // AFIR3 - 0x70
      afir3 = afir3_reg::type_id::create("afir3");
      afir3.configure(this);
      afir3.build();
//       afir3.add_hdl_path_slice("can_regfile.afir_q[3]", 0, 32);
      afir3.set_coverage(UVM_CVR_FIELD_VALS);
      reg_map.add_reg(afir3, 'h70, "RW");

    end

    // Finalize register model
    lock_model();

  endfunction

endclass
