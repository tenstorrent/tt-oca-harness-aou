// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The SFR's address decode, on every APB transfer of every test (MAS
// software-operation 7.1; integration guide 3.2): only PADDR[15:0] is decoded,
// so the register map repeats every 64 KiB; within the window an offset that
// is no register (a non-word-aligned address included) reads 0 and ignores
// writes; PSLVERR is never asserted.
//   REG-R21: PSLVERR is 0 on every transfer, mapped or not.
//   REG-R22: a read whose PADDR[15:0] is no register offset returns 0.
// Reads of mapped offsets at an alias above the window are compared with the
// register by aou_reg_alias_seq (REG-R09); writes to unmapped offsets changing
// no register by aou_reg_reserved_seq (REG-R07).
class aou_apb_decode_chk extends uvm_subscriber #(aou_apb_item);
  `uvm_component_utils(aou_apb_decode_chk)

  uvm_reg_map  map;
  int unsigned n_unmapped;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void write(aou_apb_item t);
    bit [15:0] off = t.addr[15:0];
    aou_rule_log::check("REG-R21", get_type_name());
    if (t.slverr) begin
      aou_rule_log::fire("REG-R21", get_type_name());
      `uvm_error(get_type_name(), $sformatf("REG-R21: PSLVERR on %s", t.convert2string()))
    end
    if (map == null || t.dir != AOU_APB_READ) return;
    if (off[1:0] == 2'b00 && map.get_reg_by_offset(uvm_reg_addr_t'(off)) != null) return;
    n_unmapped++;
    aou_rule_log::check("REG-R22", get_type_name());
    if (t.data != 0) begin
      aou_rule_log::fire("REG-R22", get_type_name());
      `uvm_error(get_type_name(), $sformatf(
          "REG-R22: unmapped offset 0x%04h read 0x%08h, expected 0 (%s)", off, t.data,
          t.convert2string()))
    end
  endfunction

  function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    if (n_unmapped != 0)
      `uvm_info(get_type_name(), $sformatf("%0d reads of unmapped offsets", n_unmapped), UVM_LOW)
  endfunction
endclass
