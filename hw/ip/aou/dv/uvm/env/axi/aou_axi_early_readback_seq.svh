// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// A manager that does not keep a write's bytes reserved until it lands: each
// round writes one bufferable INCR burst, waits for its B and at once reads
// the same bytes back. That is legal AXI (AXI4 A6.5: a read issued after a
// write's response), but where the port answers writes early the read may
// overtake the write and return the bytes from before it, which is the
// contract of early response (MAS 3.7). Used to reach that case on purpose;
// the scoreboard checks the write where it lands and not the read's data.
class aou_axi_early_readback_seq extends aou_axi_base_seq;
  `uvm_object_utils(aou_axi_early_readback_seq)

  bit [63:0]   base   = 64'h0;
  int unsigned rounds = 4;

  function new(string name = "aou_axi_early_readback_seq");
    super.new(name);
    hold_to_landing = 1'b0;
  endfunction

  task body();
    int unsigned msz = p_sequencer.cfg.max_size();
    aou_axi_txn t;
    for (int unsigned i = 0; i < rounds; i++) begin
      bit [63:0] a = base + 64'(i) * 64'h1000;
      bit [7:0]  len = 8'($urandom_range(3));
      for (int unsigned d = 0; d < 2; d++) begin
        t       = new_txn($sformatf("erb%0d_%s", i, d == 0 ? "wr" : "rd"));
        t.dir   = (d == 0) ? AOU_AXI_WR : AOU_AXI_RD;
        t.id    = 10'(i);
        t.addr  = a;
        t.len   = len;
        t.size  = 3'(msz);
        t.burst = AOU_AXI_INCR;
        t.lock  = 1'b0;
        t.cache = 4'h3;   // bufferable, so the write is answered early
        t.prot  = 3'd0;
        t.qos   = 4'd0;
        if (t.dir == AOU_AXI_WR) t.fill_wdata(AOU_AXI_STRB_FULL);
        send(t);
        wait_all();
      end
    end
  endtask
endclass
