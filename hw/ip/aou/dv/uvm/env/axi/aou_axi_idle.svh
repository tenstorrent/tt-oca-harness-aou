// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// What an AXI driver puts on a channel's payload while its VALID is low. AXI4
// gives those signals no meaning then (A3.2.1), so a receiver that looks at them is
// wrong. Half the ports of a seed, drawn per driver, change them to random values
// each time VALID goes low; the others keep the last beat's. +axi_idle=random or
// +axi_idle=quiet fixes it for all. The values come from a generator of the
// driver's own (an xorshift seeded from +aou_seed and the driver's name), so they
// take no draw from the thread's $urandom and the traffic of a seed is the same
// either way.
class aou_axi_idle;
  bit on;
  protected bit [31:0] state = 32'h9E37_79B9;

  function new(string who);
    string s;
    int unsigned seed = 1;
    void'($value$plusargs("aou_seed=%d", seed));
    state ^= seed;
    // The multiply keeps the ports independent: with XOR and shifts alone two names
    // would differ by the same constant in every seed.
    for (int i = 0; i < who.len(); i++) begin
      state = (state ^ 32'(who[i])) * 32'h0100_0193;
      state ^= state >> 15;
    end
    on = 1'(next32() >> 16);
    if ($value$plusargs("axi_idle=%s", s)) begin
      if (!(s inside {"random", "quiet"}))
        `uvm_fatal("aou_axi_idle", $sformatf("+axi_idle=%s is not random or quiet", s))
      on = (s == "random");
    end
    `uvm_info("aou_axi_idle", $sformatf("%s: %s payload while VALID is low", who,
                                        on ? "random" : "unchanged"), UVM_LOW)
  endfunction

  function bit [31:0] next32();
    if (state == '0) state = 32'h1;
    state ^= state << 13;
    state ^= state >> 17;
    state ^= state << 5;
    return state;
  endfunction

  function bit [63:0] next64();
    return {next32(), next32()};
  endfunction

  function bit [1023:0] next_data();
    bit [1023:0] d;
    for (int i = 0; i < 32; i++) d[32*i +: 32] = next32();
    return d;
  endfunction
endclass
