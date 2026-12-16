// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// aou_dp_seq with fixed write-data patterns (+dp_pattern=): walk1 / walk0 (a
// single 1 or 0 that moves one bit per beat across each beat's active lanes,
// so every bit of the data path carries it in turn), ones, zeros, checker
// (0x55/0xAA alternating by beat) and addr (every 8-byte word holds its own
// byte address). With loopback each pattern is read back.
//
// A walk with full-width aligned writes, full strobes and read-back
// (aou_pattern_test sets them) issues at
// least as many writes as its shortest burst needs to carry the 1 or 0 through
// every bit of its port's beat, counted before the first write, and samples
// seq.walk_cg (walk1_full, walk0_full) once its walk has crossed every bit and
// been read back. The scoreboard judges each beat.
class aou_pattern_seq extends aou_dp_seq;
  `uvm_object_utils(aou_pattern_seq)

  string       pattern = "walk1";
  protected int unsigned walk;

  protected int cv_walk;
  covergroup walk_cg;
    cp_walk: coverpoint cv_walk {
      `AOU_PATTERN_FC_WALK(AOU_FC_CG)
    }
  endgroup
  protected aou_fc_group fc_walk;

  function new(string name = "aou_pattern_seq");
    aou_fc_point p;
    bit fresh;
    super.new(name);
    void'($value$plusargs("dp_pattern=%s", pattern));
    walk_cg = new();
    fc_walk = aou_fc_db::get().group("seq.walk_cg", fresh);
    if (fresh) begin
      p = fc_walk.cp("cp_walk"); `AOU_PATTERN_FC_WALK(AOU_FC_REG)
      fc_walk.plan("7.4", "cp_walk", "walk1_full");
      fc_walk.plan("7.5", "cp_walk", "walk0_full");
    end
  endfunction

  task body();
    int unsigned bits;
    bit full = 1'b0;
    get_knobs();
    // Only full-width aligned writes with full strobes, each read back, carry
    // the walk through every bit as written.
    if ((pattern == "walk1" || pattern == "walk0") && knobs.full_size &&
        knobs.align == aou_dp_knobs::DP_ALIGN_ALIGNED &&
        knobs.strb == aou_dp_knobs::DP_STRB_FULL && knobs.loopback) begin
      int unsigned need;
      bits = 8 * p_sequencer.cfg.data_bytes;
      need = (bits + min_beats() - 1) / min_beats();
      if (num_txns < need) num_txns = need;
      full = 1'b1;
    end
    super.body();
    // Every write was a full beat, so the walk visited bit (walk % bits).
    if (full && walk >= bits) begin
      cv_walk = (pattern == "walk0") ? 1 : 0;
      walk_cg.sample();
      fc_walk.sample(cv_walk);
    end
  endtask

  // The fewest beats a full-width write of this sequence can have: the
  // shortest listed length, held to the agent's limit and the 4KB slot.
  protected function int unsigned min_beats();
    int unsigned nb = p_sequencer.cfg.data_bytes;
    int unsigned m = len_limit(1'b1);
    if (knobs.lens.size() == 0) return 1;
    foreach (knobs.lens[i]) if (knobs.lens[i] < m) m = knobs.lens[i];
    if ((m + 1) * nb > 4096) m = 4096 / nb - 1;
    return m + 1;
  endfunction

  protected virtual function void shape_txn(aou_axi_txn t, bit [63:0] base);
    super.shape_txn(t, base);
    if (t.dir != AOU_AXI_WR) return;
    foreach (t.data[i]) begin
      int unsigned lo = 8 * t.lane_lo(i);
      int unsigned nbits = 8 * (t.lane_hi(i) - t.lane_lo(i) + 1);
      bit [1023:0] one = 1024'd1;
      case (pattern)
        "walk1": t.data[i] = one << (lo + walk % nbits);
        "walk0": t.data[i] = ~(one << (lo + walk % nbits));
        "ones": t.data[i] = '1;
        "zeros": t.data[i] = '0;
        "checker": t.data[i] = {128{(walk % 2 == 0) ? 8'h55 : 8'hAA}};
        "addr": begin
          bit [63:0] a = t.beat_addr(i) & ~(64'(t.data_bytes) - 64'd1);
          for (int unsigned w = 0; w < 16; w++) t.data[i][64*w +: 64] = a + 64'(8 * w);
        end
        default: `uvm_fatal(get_type_name(), {"bad +dp_pattern=", pattern})
      endcase
      walk++;
    end
  endfunction
endclass
