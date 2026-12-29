// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Reset values of the fields the RDL gives none (status fields driven by the
// hardware, and the INFO captures of the W1C errors), which uvm_reg_hw_reset_seq
// therefore skips. Expected after a reset with no traffic and the FDI link
// down, from MAS software-operation 7.1 Table 7 and the text under it:
// MST_TR_COMPLETE, SLV_TR_COMPLETE and ACTIVATE_STATE_DISABLED 1,
// ACTIVATE_STATE_ENABLED, INT_DEACTIVATE_PROPERTY and DEST_RP_DUP 0, WRITE_RESP_DONE 1 on
// an RP the build has and 0 on one it does not, every *_INFO field 0.
//  REG-R23: each such field reads that value. A field missing from the list
//           is reported, so a new one gets an expectation.
//  REG-R03: writing 1 to DEST_RP_DUP, with DEST_RP unchanged, leaves it 0. The
//           access check leaves this field out, as it follows DEST_RP.
class aou_reg_status_reset_seq extends aou_reg_base_seq;
  `uvm_object_utils(aou_reg_status_reset_seq)

  int unsigned rp_count = 4;

  function new(string name = "aou_reg_status_reset_seq");
    super.new(name);
  endfunction

  // The register's RP index, or -1.
  static function int rp_of(uvm_reg rg);
    string n = rg.get_name();
    if (n.len() < 4 || n.substr(n.len() - 3, n.len() - 2) != "rp") return -1;
    return n.substr(n.len() - 1, n.len() - 1).atoi();
  endfunction

  // The documented value, or -1 for a field with none.
  function int expected(uvm_reg_field f);
    string n = f.get_name();
    int rp = rp_of(f.get_parent());
    if (n inside {"mst_tr_complete", "slv_tr_complete", "activate_state_disabled"}) return 1;
    if (n inside {"activate_state_enabled", "int_deactivate_property", "dest_rp_dup"}) return 0;
    if (n == "write_resp_done") return (rp >= 0 && rp < int'(rp_count)) ? 1 : 0;
    if (n.len() > 5 && n.substr(n.len() - 5, n.len() - 1) == "_info") return 0;
    return -1;
  endfunction

  task write_dup();
    uvm_reg_field f = rm.dest_rp.dest_rp_dup;
    uvm_reg_data_t v;
    wr_reg(rm.dest_rp, base_value(rm.dest_rp) | aou_reg_policy::field_mask(f));
    rd_reg(rm.dest_rp, v);
    if ((v & aou_reg_policy::field_mask(f)) != 0)
      `uvm_error(get_type_name(), $sformatf(
          "REG-R03: DEST_RP reads 0x%08h after writing 1 to the read-only DEST_RP_DUP", v))
  endtask

  task body();
    uvm_reg regs[$];
    get_regs(regs);
    foreach (regs[i]) begin
      uvm_reg_field fields[$];
      uvm_reg_data_t v;
      bit any = 1'b0;
      regs[i].get_fields(fields);
      foreach (fields[k]) if (!fields[k].has_reset()) any = 1'b1;
      if (!any) continue;
      rd_reg(regs[i], v);
      foreach (fields[k]) begin
        uvm_reg_data_t got;
        int exp;
        if (fields[k].has_reset()) continue;
        exp = expected(fields[k]);
        got = (v & aou_reg_policy::field_mask(fields[k])) >> fields[k].get_lsb_pos();
        if (exp < 0) begin
          `uvm_error(get_type_name(), $sformatf(
              "REG-R23: %s has no reset value in the RDL and none listed here (read 0x%0h)",
              fields[k].get_full_name(), got))
        end else if (got != uvm_reg_data_t'(exp)) begin
          `uvm_error(get_type_name(), $sformatf(
              "REG-R23: %s reads 0x%0h after reset, expected 0x%0h (MAS 7.1 Table 7)",
              fields[k].get_full_name(), got, exp))
        end else begin
          `uvm_info(get_type_name(), $sformatf("%s = 0x%0h after reset",
                                               fields[k].get_full_name(), got), UVM_MEDIUM)
        end
      end
    end
    write_dup();
  endtask
endclass
