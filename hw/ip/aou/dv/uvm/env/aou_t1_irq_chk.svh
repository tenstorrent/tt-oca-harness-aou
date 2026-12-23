// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Interrupt pins against their status bits and masks, in every test (MAS
// interrupts-errors 4, software-operation 7.2.1; RDL AOU_INTERRUPT_MASK and the
// W1C status fields). Each interrupt output is the OR of its status bits, each
// gated by its mask bit; the mask gates the pin, not the status, and a status
// bit holds until a write of 1 to it or a core reset (I_RESETN or
// AOU_SW_RESET):
//   INT_REQ_LINKRESET     LP_LINKRESET ACT_ACK_ERR, DEACT_ACK_ERR,
//                         INVALID_ACTMSG_ERR, MSGCREDIT_ERR, each with its own
//                         INT_REQ_LINKRESET_*_MASK (MAS 7.2.3)
//   INT_SI0_ID_MISMATCH   AXI_SLV_ID_MISMATCH_ERR_RPn B/RID errors, INT_SI0_ID_MISMATCH_MASK
//   INT_MI0_ID_MISMATCH   ERROR_INFO_RPn SPLIT_B/RID errors, INT_MI0_ID_MISMATCH_MASK
//   INT_EARLY_RESP_ERR    WRITE_EARLY_RESPONSE_RPn.WRITE_RESP_ERR, INT_EARLY_RESP_MASK
//   INT_ACTIVATE_START    AOU_INIT.INT_ACTIVATE_START, no mask (MAS 7.2.1 lists none)
//   INT_DEACTIVATE_START  AOU_INIT.INT_DEACTIVATE_START, no mask
//   INT_FDI_LINK_DOWN     AOU_INIT.INT_FDI_LINK_DOWN, INT_FDI_LINK_DOWN_MASK
// INT_EARLY_WDT_ERR is judged by aou_t1_wdt_chk (FEAT-R27) from its status
// taps; here it only feeds the coverage.
//
// Black-box: the status is known only from the register reads software makes
// (in any test), the mask from the writes to AOU_INTERRUPT_MASK. Reads and
// writes are seen on the SFR's APB port on the core clock (aou_wdt_if, the tap
// aou_t1_wdt_chk judges its reads on), so a read is compared with the pins in
// the cycle the SFR samples the register (the setup cycle; the data returns in
// the access cycle). No document gives a delay between a status bit or a mask
// and its pin; the pin is judged in the same cycle as the status it reflects
// (taken from the RTL, where each pin is a combinational function of the
// status and mask flops).
//   REG-R12: a read showing a status bit set with its mask clear finds the
//            interrupt high in the cycle the register was sampled.
//   REG-R13: an interrupt whose mask bits are all set is low (every cycle).
//   REG-R14: an interrupt falls only in the cycle after a write to one of its
//            status registers or to AOU_INTERRUPT_MASK, or with a core reset
//            (the status bits are sticky).
//   REG-R15: an interrupt that stays high is explained by a set, unmasked
//            status bit: from its rise (or the last write to its status or
//            mask registers) on, the status bits are sticky, so once reads of
//            every register holding its bits have shown none set and
//            unmasked, with the pin high throughout, the pin was high with no
//            cause.
// Cost: a few comparisons per cycle; per read, a scan of at most 20 entries.
// cg_irq (plan 19.x) records status x mask x pin at every read, and the
// write-1-to-clear cases. cg_tmo (plan 1.3, 2.6, 3.18, 19.10) records each Ack
// or MsgCredit time-out a read of LP_LINKRESET first shows set: its source,
// the time-out value read with it and its mask bit. When it fired is judged
// by the time-out sequence (T1-L17); this group shows which values and masks
// were run. cg_actmsg_irq (plan 19.10) records, at each read of LP_LINKRESET
// showing INVALID_ACTMSG_ERR set, whether its mask bit was set and the
// interrupt pin then: masked with the pin low is the interrupt masked.
class aou_t1_irq_chk extends uvm_component;
  `uvm_component_utils(aou_t1_irq_chk)

  localparam int N_IRQ = 8;
  localparam int WDT = 7;          // INT_EARLY_WDT_ERR: coverage only
  localparam int MAX_SLOT = 32;

  aou_core     rm;
  int unsigned n_rp = AOU_T1_RP_COUNT;

  int unsigned s_src;
  int unsigned s_state;
  int unsigned s_w1c;
  covergroup cg_irq;
    cp_src: coverpoint s_src {
      `AOU_T1_IRQ_FC_SRC(AOU_FC_CG)
    }
    cp_state: coverpoint s_state {
      `AOU_T1_IRQ_FC_STATE(AOU_FC_CG)
    }
    x_state: cross cp_src, cp_state;
  endgroup
  covergroup cg_irq_w1c;
    cp_src: coverpoint s_src {
      `AOU_T1_IRQ_FC_SRC(AOU_FC_CG)
    }
    cp_w1c: coverpoint s_w1c {
      `AOU_T1_IRQ_FC_W1C(AOU_FC_CG)
    }
    x_w1c: cross cp_src, cp_w1c;
  endgroup
  int unsigned t_src;
  int unsigned t_val;
  int unsigned t_mask;
  covergroup cg_tmo;
    cp_src: coverpoint t_src {
      `AOU_T1_TMO_FC_SRC(AOU_FC_CG)
    }
    cp_val: coverpoint t_val {
      `AOU_T1_TMO_FC_VAL(AOU_FC_CG)
    }
    cp_mask: coverpoint t_mask {
      `AOU_T1_TMO_FC_MASK(AOU_FC_CG)
    }
    x_val: cross cp_src, cp_val;
    x_mask: cross cp_src, cp_mask;
  endgroup
  int unsigned a_state;
  covergroup cg_actmsg_irq;
    cp_irq: coverpoint a_state {
      `AOU_T1_ACTMSG_FC_IRQ(AOU_FC_CG)
    }
  endgroup
  aou_fc_group fc_irq;
  aou_fc_group fc_w1c;
  aou_fc_group fc_tmo;
  aou_fc_group fc_actmsg;

  protected virtual aou_wdt_if vif;

  // One entry per (interrupt, register): the register's status bits for that
  // interrupt and, per bit, the AOU_INTERRUPT_MASK bit that gates it (-1: none).
  protected int unsigned n_slot;
  protected bit [15:0]   slot_addr[MAX_SLOT];
  protected int unsigned slot_irq[MAX_SLOT];
  protected bit [31:0]   slot_bits[MAX_SLOT];
  protected int          slot_msk[MAX_SLOT][32];
  protected bit [31:0]   irq_slots[N_IRQ];     // the entries of each interrupt the build has
  protected bit [31:0]   irq_masks[N_IRQ];     // its mask bits
  protected bit [15:0]   mask_addr;
  // LP_LINKRESET: the address and, per time-out source (cg_tmo order), the
  // status bit, the LSB of its 3-bit value field and its mask bit.
  protected bit [15:0]   lr_addr;
  protected int unsigned tmo_bit[3];
  protected int unsigned tmo_val[3];
  protected int unsigned tmo_msk[3];
  protected int unsigned actmsg_bit;     // LP_LINKRESET INVALID_ACTMSG_ERR
  protected int unsigned actmsg_msk;     // its AOU_INTERRUPT_MASK bit

  protected bit          in_rst = 1'b1;
  protected bit [31:0]   mask;                 // AOU_INTERRUPT_MASK as the SFR holds it
  protected bit [N_IRQ-1:0] pin_p;
  protected int unsigned run_id[N_IRQ];
  protected bit          run_open[N_IRQ];
  protected bit [31:0]   cand[N_IRQ];          // entries a read has not yet ruled out
  protected bit          run_rep[N_IRQ];
  protected bit          mask_rep[N_IRQ];
  protected bit [31:0]   known_set[MAX_SLOT];  // bits a read showed set, not cleared since
  // The write set up in the previous cycle (it took effect on this edge).
  protected bit          wr_p;
  protected bit [15:0]   wr_addr_p;
  // A read set up in one cycle, judged when its data returns.
  protected bit          rd_pend;
  protected bit [15:0]   rd_addr;
  protected bit [N_IRQ-1:0] rd_pins;
  protected bit [31:0]   rd_mask;
  protected int unsigned rd_run[N_IRQ];
  // Race coverage: a write-1-to-clear acted on the last edge; the pin then.
  protected bit          race_w[N_IRQ];
  protected bit          race_pin[N_IRQ];
  protected bit          race_only[N_IRQ];     // it cleared the only bit a read showed set

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    cg_irq = new();
    cg_irq_w1c = new();
    cg_tmo = new();
    cg_actmsg_irq = new();
    db = aou_fc_db::get();
    fc_irq = db.group("env.cg_irq", fresh);
    if (fresh) begin
      p = fc_irq.cp("cp_src"); `AOU_T1_IRQ_FC_SRC(AOU_FC_REG)
      p = fc_irq.cp("cp_state"); `AOU_T1_IRQ_FC_STATE(AOU_FC_REG)
      p = fc_irq.add_cross("x_state", "cp_src cp_state");
      // INT_ACTIVATE_START and INT_DEACTIVATE_START have no mask bit.
      `AOU_FC_REG_XIGN("act_start|deact_start,s0m1p0|s1m1p0")
      fc_irq.plan("19.1", "x_state", "act_start,*");
      fc_irq.plan("19.2", "x_state", "deact_start,*");
      fc_irq.plan("19.5", "x_state", "early_resp,s1m0p1");
      fc_irq.plan("19.6", "x_state", "linkreset,s1m0p1");
      fc_irq.plan("19.7", "x_state", "si0_id,s1m1p0");
      fc_irq.plan("19.8", "x_state", "mi0_id,s1m1p0");
      // The M-port ID mismatch needs a response that answers no request,
      // which only aou_id_mismatch_test injects (MAS 7.2.2 detection); its
      // states and clears are that test's evidence for the interrupt.
      fc_irq.plan("9.9 19.4", "x_state", "mi0_id,*");
      fc_irq.plan("19.9", "x_state", "early_resp,s1m1p0");
      fc_irq.plan("19.10", "x_state", "linkreset,s1m1p0");
      fc_irq.plan("16.21", "x_state", "early_wdt,s1m1p0");
    end
    fc_w1c = db.group("env.cg_irq_w1c", fresh);
    if (fresh) begin
      p = fc_w1c.cp("cp_src"); `AOU_T1_IRQ_FC_SRC(AOU_FC_REG)
      p = fc_w1c.cp("cp_w1c"); `AOU_T1_IRQ_FC_W1C(AOU_FC_REG)
      p = fc_w1c.add_cross("x_w1c", "cp_src cp_w1c");
      // A race needs a new error on demand in the cycle of the clear, which the
      // bench provokes for the early-response error (aou_int_vseq race mode).
      // The others are no target: an ID mismatch needs a response nobody asked
      // for, after which the port is undefined until a reset, so a race needs
      // one reset per trial (in a sweep every later trial would be judged
      // inside that window), and which of a same-cycle set and clear wins is
      // in no document; the watchdog expires
      // once per reset, the LinkReset causes and the activation interrupts
      // need a time-out or a link recovery per trial.
      // A write of 1 to a set subordinate-side ID-mismatch bit is a target
      // although the S port is given up after the stray that sets it
      // (DECISIONS.md D22): the clear is part of the documented report (MAS
      // 7.2.2), and the interrupt test judges it (modes multi and all) while
      // that S port presents no response that could set the bit again.
      `AOU_FC_REG_XIGN({"linkreset|si0_id|mi0_id|act_start|deact_start|link_down|early_wdt,",
                        "clear_race"})
      fc_w1c.plan("19.11");
      fc_w1c.plan("20.13", "x_w1c", "si0_id,clear_set");
      fc_w1c.plan("9.9 19.4", "x_w1c", "mi0_id,clear_none|clear_set");
    end
    fc_tmo = db.group("env.cg_tmo", fresh);
    if (fresh) begin
      p = fc_tmo.cp("cp_src"); `AOU_T1_TMO_FC_SRC(AOU_FC_REG)
      p = fc_tmo.cp("cp_val"); `AOU_T1_TMO_FC_VAL(AOU_FC_REG)
      p = fc_tmo.cp("cp_mask"); `AOU_T1_TMO_FC_MASK(AOU_FC_REG)
      p = fc_tmo.add_cross("x_val", "cp_src cp_val");
      p = fc_tmo.add_cross("x_mask", "cp_src cp_mask");
      fc_tmo.plan("1.3", "x_val", "act_ack,*");
      fc_tmo.plan("2.6", "x_val", "deact_ack,*");
      fc_tmo.plan("3.18", "x_val", "msgcredit,*");
      fc_tmo.plan("19.10", "x_mask", "*,masked");
    end
    fc_actmsg = db.group("env.cg_actmsg_irq", fresh);
    if (fresh) begin
      p = fc_actmsg.cp("cp_irq"); `AOU_T1_ACTMSG_FC_IRQ(AOU_FC_REG)
      fc_actmsg.plan("19.10", "cp_irq", "masked");
    end
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db #(virtual aou_wdt_if)::get(this, "", "wdt", vif))
      `uvm_fatal(get_type_name(), "no aou_wdt_if under config_db key wdt")
  endfunction

  protected function int unsigned field_pos(uvm_reg rg, string f);
    uvm_reg_field fld = rg.get_field_by_name(f);
    if (fld == null) `uvm_fatal(get_type_name(), $sformatf("no field %s in %s", f, rg.get_name()))
    return fld.get_lsb_pos();
  endfunction

  // One entry: interrupt i, register rname, rp the RP it belongs to (-1:
  // shared), up to four status fields fN with the mask field mN that gates
  // each ("" for none).
  protected function void add_slot(int unsigned i, string rname, int rp,
                                   string f0, string m0, string f1 = "", string m1 = "",
                                   string f2 = "", string m2 = "", string f3 = "",
                                   string m3 = "");
    uvm_reg rg = rm.get_reg_by_name(rname);
    uvm_reg mr = rm.get_reg_by_name("aou_interrupt_mask");
    string flds[4];
    string msks[4];
    if (rg == null) `uvm_fatal(get_type_name(), $sformatf("no register %s", rname))
    flds[0] = f0; flds[1] = f1; flds[2] = f2; flds[3] = f3;
    msks[0] = m0; msks[1] = m1; msks[2] = m2; msks[3] = m3;
    slot_addr[n_slot] = 16'(rg.get_offset());
    slot_irq[n_slot] = i;
    slot_bits[n_slot] = '0;
    for (int b = 0; b < 32; b++) slot_msk[n_slot][b] = -1;
    for (int k = 0; k < 4; k++) begin
      int unsigned b;
      if (flds[k] == "") continue;
      b = field_pos(rg, flds[k]);
      slot_bits[n_slot][b] = 1'b1;
      if (msks[k] != "") begin
        slot_msk[n_slot][b] = int'(field_pos(mr, msks[k]));
        irq_masks[i][field_pos(mr, msks[k])] = 1'b1;
      end
    end
    if (rp < 0 || rp < int'(n_rp)) irq_slots[i][n_slot] = 1'b1;
    n_slot++;
  endfunction

  function void end_of_elaboration_phase(uvm_phase phase);
    super.end_of_elaboration_phase(phase);
    if (rm == null) `uvm_fatal(get_type_name(), "rm (register model) not set")
    mask_addr = 16'(rm.get_reg_by_name("aou_interrupt_mask").get_offset());
    begin
      uvm_reg lr = rm.get_reg_by_name("lp_linkreset");
      uvm_reg mr = rm.get_reg_by_name("aou_interrupt_mask");
      lr_addr = 16'(lr.get_offset());
      tmo_bit[0] = field_pos(lr, "act_ack_err");
      tmo_bit[1] = field_pos(lr, "deact_ack_err");
      tmo_bit[2] = field_pos(lr, "msgcredit_err");
      tmo_val[0] = field_pos(lr, "ack_time_out_value");
      tmo_val[1] = tmo_val[0];
      tmo_val[2] = field_pos(lr, "msgcredit_time_out_value");
      tmo_msk[0] = field_pos(mr, "int_req_linkreset_act_ack_mask");
      tmo_msk[1] = field_pos(mr, "int_req_linkreset_deact_ack_mask");
      tmo_msk[2] = field_pos(mr, "int_req_linkreset_msgcredit_timeout_mask");
      actmsg_bit = field_pos(lr, "invalid_actmsg_err");
      actmsg_msk = field_pos(mr, "int_req_linkreset_invalid_actmsg_mask");
    end
    add_slot(0, "lp_linkreset", -1, "act_ack_err", "int_req_linkreset_act_ack_mask",
             "deact_ack_err", "int_req_linkreset_deact_ack_mask",
             "invalid_actmsg_err", "int_req_linkreset_invalid_actmsg_mask",
             "msgcredit_err", "int_req_linkreset_msgcredit_timeout_mask");
    for (int r = 0; r < 4; r++) begin
      add_slot(1, $sformatf("axi_slv_id_mismatch_err_rp%0d", r), r,
               "axi_slv_bid_mismatch_err", "int_si0_id_mismatch_mask",
               "axi_slv_rid_mismatch_err", "int_si0_id_mismatch_mask");
      add_slot(2, $sformatf("error_info_rp%0d", r), r,
               "split_bid_mismatch_err", "int_mi0_id_mismatch_mask",
               "split_rid_mismatch_err", "int_mi0_id_mismatch_mask");
      add_slot(3, $sformatf("write_early_response_rp%0d", r), r,
               "write_resp_err", "int_early_resp_mask");
      add_slot(WDT, $sformatf("write_early_response_rp%0d", r), r,
               "wdt_trans_timeout_err", "int_early_wdt_mask");
    end
    add_slot(4, "aou_init", -1, "int_activate_start", "");
    add_slot(5, "aou_init", -1, "int_deactivate_start", "");
    add_slot(6, "aou_init", -1, "int_fdi_link_down", "int_fdi_link_down_mask");
  endfunction

  protected function void clear();
    mask = '0;
    rd_pend = 1'b0;
    wr_p = 1'b0;
    for (int i = 0; i < N_IRQ; i++) begin
      run_open[i] = 1'b0;
      run_rep[i] = 1'b0;
      mask_rep[i] = 1'b0;
      race_w[i] = 1'b0;
    end
    for (int s = 0; s < MAX_SLOT; s++) known_set[s] = '0;
  endfunction

  // Status bits of entry s in d that their mask (m) lets through.
  protected function bit [31:0] unmasked(int unsigned s, bit [31:0] d, bit [31:0] m);
    bit [31:0] u = d & slot_bits[s];
    for (int b = 0; b < 32; b++)
      if (u[b] && slot_msk[s][b] >= 0 && m[slot_msk[s][b]]) u[b] = 1'b0;
    return u;
  endfunction

  // Every mask bit of interrupt i is set (an interrupt without one is never masked).
  protected function bit all_masked(int unsigned i, bit [31:0] m);
    return irq_masks[i] != 0 && (irq_masks[i] & ~m) == 0;
  endfunction

  protected function bit touches(int unsigned i, bit [15:0] a);
    if (a == mask_addr) return 1'b1;
    for (int unsigned s = 0; s < n_slot; s++)
      if (slot_irq[s] == i && slot_addr[s] == a) return 1'b1;
    return 1'b0;
  endfunction

  protected function int unsigned n_irq_slots(int unsigned i);
    return $countones(irq_slots[i]);
  endfunction

  protected function void sample_state(int unsigned i, int unsigned st);
    s_src = i;
    s_state = st;
    cg_irq.sample();
    fc_irq.sample(int'(i), int'(st));
  endfunction

  protected function void sample_w1c(int unsigned i, int unsigned k);
    s_src = i;
    s_w1c = k;
    cg_irq_w1c.sample();
    fc_w1c.sample(int'(i), int'(k));
  endfunction

  // An LP_LINKRESET read: each time-out bit set now and not at the previous
  // read (known: the bits that read showed, cleared by writes of 1 since).
  // Not while a test has given up on the activation handshake (aou_unjudged).
  protected function void sample_tmo(bit [31:0] d, bit [31:0] known);
    if (aou_unjudged::off(AOU_UJ_LINK)) return;
    for (int unsigned k = 0; k < 3; k++) begin
      if (!d[tmo_bit[k]] || known[tmo_bit[k]]) continue;
      t_src = k;
      t_val = (d >> tmo_val[k]) & 32'h7;
      t_mask = 32'(rd_mask[tmo_msk[k]]);
      cg_tmo.sample();
      fc_tmo.sample(int'(t_src), int'(t_val), int'(t_mask));
    end
  endfunction

  // An LP_LINKRESET read showing INVALID_ACTMSG_ERR set: its mask bit and the
  // pin. Also while a test has given up on the activation handshake: the
  // status and the interrupt are the documented report of the invalid message
  // (MAS 7.2.3), judged throughout (REG-R12 to R15).
  protected function void sample_actmsg(bit [31:0] d);
    if (!d[actmsg_bit]) return;
    a_state = 32'({rd_mask[actmsg_msk], rd_pins[0]});
    cg_actmsg_irq.sample();
    fc_actmsg.sample(int'(a_state));
  endfunction

  // A read of register a returned d; rd_* hold its setup cycle.
  protected function void judge_read(bit [15:0] a, bit [31:0] d);
    for (int unsigned s = 0; s < n_slot; s++) begin
      int unsigned i = slot_irq[s];
      bit [31:0] st = d & slot_bits[s];
      bit [31:0] um;
      bit m;
      if (slot_addr[s] != a) continue;
      um = unmasked(s, d, rd_mask);
      // The mask of the set bits (all of them masked), or of any bit when none is set.
      if (st != 0) m = um == 0 && irq_masks[i] != 0;
      else m = (irq_masks[i] & rd_mask) != 0;
      sample_state(i, 32'({st != 0, m, rd_pins[i]}));
      if (a == lr_addr && i == 0) begin
        sample_tmo(d, known_set[s]);
        sample_actmsg(d);
      end
      known_set[s] = st;
      if (i == WDT) continue;
      aou_rule_log::check("REG-R12", get_type_name());
      if (um != 0 && !rd_pins[i]) begin
        aou_rule_log::fire("REG-R12", get_type_name());
        `uvm_error(get_type_name(), $sformatf(
            {"REG-R12: %s low while register 0x%04h reads 0x%08h with status bits 0x%08h set and ",
             "not masked (AOU_INTERRUPT_MASK 0x%08h)"}, aou_t1_status::int_name(i), a, d, um,
            rd_mask))
      end
      if (rd_pins[i] && um == 0 && run_open[i] && rd_run[i] == run_id[i] && irq_slots[i][s]) begin
        cand[i][s] = 1'b0;
        aou_rule_log::check("REG-R15", get_type_name());
        if (cand[i] == 0 && !run_rep[i]) begin
          run_rep[i] = 1'b1;
          aou_rule_log::fire("REG-R15", get_type_name());
          `uvm_error(get_type_name(), $sformatf(
              {"REG-R15: %s high throughout while every register holding its status bits read ",
               "none set and unmasked (last: 0x%04h = 0x%08h, AOU_INTERRUPT_MASK 0x%08h)"},
              aou_t1_status::int_name(i), a, d, rd_mask))
        end
      end
    end
  endfunction

  // A write of d to register a, in its setup cycle (the SFR acts on this edge).
  protected function void on_write(bit [15:0] a, bit [31:0] d, bit [N_IRQ-1:0] pins);
    for (int unsigned s = 0; s < n_slot; s++) begin
      int unsigned i = slot_irq[s];
      bit [31:0] w = d & slot_bits[s];
      if (slot_addr[s] != a || w == 0) continue;
      if ((w & known_set[s]) != 0) begin
        sample_w1c(i, 1);
        race_only[i] = n_irq_slots(i) == 1 && (known_set[s] & ~w) == 0;
      end else begin
        race_only[i] = 1'b0;
        if (!pins[i] && (irq_masks[i] & mask) == 0) sample_w1c(i, 0);
      end
      race_w[i] = 1'b1;
      race_pin[i] = pins[i];
      known_set[s] &= ~w;
    end
    if (a == mask_addr) mask = d;
  endfunction

  // A clear racing a new error: in the cycle after the clear acted, the pin is
  // high although it was low (or its only set bit was cleared), so a status
  // bit was set on the same edge the clear acted on.
  protected function void watch_race(bit [N_IRQ-1:0] pins);
    for (int i = 0; i < N_IRQ; i++) begin
      if (!race_w[i]) continue;
      race_w[i] = 1'b0;
      if (pins[i] && (!race_pin[i] || race_only[i])) sample_w1c(i, 2);
    end
  endfunction

  protected function void per_cycle(bit [N_IRQ-1:0] pins);
    for (int i = 0; i < N_IRQ; i++) begin
      if (i == WDT) continue;
      aou_rule_log::check("REG-R13", get_type_name());
      if (pins[i] && all_masked(i, mask)) begin
        if (!mask_rep[i]) begin
          aou_rule_log::fire("REG-R13", get_type_name());
          `uvm_error(get_type_name(), $sformatf(
              "REG-R13: %s high with every mask bit set (AOU_INTERRUPT_MASK 0x%08h)",
              aou_t1_status::int_name(i), mask))
        end
        mask_rep[i] = 1'b1;
      end else begin
        mask_rep[i] = 1'b0;
      end
      if (pin_p[i] && !pins[i]) begin
        aou_rule_log::check("REG-R14", get_type_name());
        if (!(wr_p && touches(i, wr_addr_p))) begin
          aou_rule_log::fire("REG-R14", get_type_name());
          `uvm_error(get_type_name(), $sformatf(
              {"REG-R14: %s fell with no write to its status or mask registers and no core ",
               "reset (its status bits are write-1-to-clear)"}, aou_t1_status::int_name(i)))
        end
      end
      if (!pins[i]) begin
        run_open[i] = 1'b0;
      end else if (!pin_p[i] || (wr_p && touches(i, wr_addr_p))) begin
        run_id[i]++;
        run_open[i] = 1'b1;
        run_rep[i] = 1'b0;
        cand[i] = irq_slots[i];
      end
    end
  endfunction

  task run_phase(uvm_phase phase);
    forever begin
      bit [N_IRQ-1:0] pins;
      bit wr_now;
      @(vif.mon_cb);
      if (vif.mon_cb.core_rst_n !== 1'b1) begin
        clear();
        in_rst = 1'b1;
        continue;
      end
      pins = vif.mon_cb.ints;
      if (in_rst) begin
        // Out of reset every status bit is 0; a pin high now opens a run.
        in_rst = 1'b0;
        pin_p = '0;
      end
      per_cycle(pins);
      watch_race(pins);
      if (rd_pend && vif.mon_cb.psel === 1'b1 && vif.mon_cb.penable === 1'b1 &&
          vif.mon_cb.pready === 1'b1) begin
        rd_pend = 1'b0;
        judge_read(rd_addr, vif.mon_cb.prdata);
      end
      wr_now = 1'b0;
      if (vif.mon_cb.psel === 1'b1 && vif.mon_cb.penable === 1'b0) begin
        if (vif.mon_cb.pwrite === 1'b1) begin
          wr_now = 1'b1;
          wr_addr_p = vif.mon_cb.paddr;
          on_write(vif.mon_cb.paddr, vif.mon_cb.pwdata, pins);
        end else begin
          rd_pend = 1'b1;
          rd_addr = vif.mon_cb.paddr;
          rd_pins = pins;
          rd_mask = mask;
          rd_run = run_id;
        end
      end
      wr_p = wr_now;
      pin_p = pins;
    end
  endtask
endclass
