// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// One random stream of the per-seed draw (aou_t1_env_cfg). Every knob group,
// and inside the feature group every feature, draws from a stream of its own,
// seeded from the run's seed, the test's name and the stream's name. Changing
// what one group or feature draws (+<group>_wts, +feat, a test that sets a
// feature itself) therefore leaves every other stream's values as they were,
// and since no stream touches the simulator's own random state, the traffic's
// random choices too: same seed, one thing changed. The test's name is hashed
// in because a regression's seeds are small and shared by every scenario;
// without it every test at a given seed would draw the same configuration.
// The streams draw a fixed number of values wherever that is cheap, so even
// within one stream a changed weight changes only the outcome it steers.
// The stream's name is the object's name.
class aou_t1_draw extends uvm_object;
  `uvm_object_utils(aou_t1_draw)
  protected int unsigned s;

  function new(string name = "aou_t1_draw");
    string       test = "";
    string       key;
    int unsigned seed = 0;
    super.new(name);
    if (!$value$plusargs("ntb_random_seed=%d", seed))
      void'($value$plusargs("verilator+seed+%d", seed));
    void'($value$plusargs("UVM_TESTNAME=%s", test));
    key = {test, "/", name};
    s = seed;
    foreach (key[i]) s = s * 32'd31 + 32'(key[i]);
    // A strong final mix, so streams whose names differ in one letter start
    // far apart.
    s ^= s >> 16;
    s *= 32'h85EB_CA6B;
    s ^= s >> 13;
    s *= 32'hC2B2_AE35;
    s ^= s >> 16;
    if (s == 0) s = 32'd1;
  endfunction

  // The next 32-bit value (xorshift32).
  function int unsigned word();
    s ^= s << 13;
    s ^= s >> 17;
    s ^= s << 5;
    return s;
  endfunction

  // A value in [0, n); 0 when n is 0.
  function int unsigned below(int unsigned n);
    int unsigned w = word();
    return (n == 0) ? 0 : w % n;
  endfunction

  // A value in [lo, hi].
  function int unsigned in_range(int unsigned hi, int unsigned lo = 0);
    return lo + below(hi - lo + 1);
  endfunction

  // True on pct percent of the draws.
  function bit pct(int unsigned p);
    return below(100) < p;
  endfunction
endclass
