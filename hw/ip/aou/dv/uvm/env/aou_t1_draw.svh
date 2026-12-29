// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// One random stream of the per-seed draw (aou_t1_env_cfg). Every knob group,
// and inside the feature group every feature, draws from a stream of its own,
// seeded from the run's seed, the scenario's name, the build configuration and
// the stream's name. Changing what one group or feature draws (+<group>_wts, +feat,
// a test that sets a feature itself) therefore leaves every other stream's
// values as they were, and since no stream touches the simulator's own random
// state, the traffic's random choices too: same seed, one thing changed. The
// scenario's name is hashed in because a regression's seeds are small and
// shared by every scenario; without it every scenario at a given seed would
// draw the same configuration. It is the testlist entry's name
// (+aou_scenario, which scripts/run_list.py passes), so two entries of one test
// class draw apart too; a run started without it hashes the test's class
// (+UVM_TESTNAME). To repeat a regression's run by hand, pass its
// +aou_scenario as well as its seed. The build configuration (+aou_config, which the Makefile
// passes) is hashed in for the same reason across builds: a regression runs
// each scenario's seeds on every build, and each build should meet its own
// draws rather than the same ones again.
// The streams draw a fixed number of values wherever that is cheap, so even
// within one stream a changed weight changes only the outcome it steers.
// The stream's name is the object's name.
class aou_t1_draw extends uvm_object;
  `uvm_object_utils(aou_t1_draw)
  protected int unsigned s;
  protected static bit   seed_warned;

  // The run's seed: +aou_seed, which the Makefile passes on every simulator,
  // else the VCS or Verilator seed plusarg (a runner that sets only those, such
  // as the harness's). With none of them every run draws as seed 0, so that is
  // reported once: on Xcelium or Questa started by hand, the tool's own seed
  // switch is invisible here, and every seed would draw the same configuration.
  // It is a note at every verbosity, not an error: the run itself is valid.
  static function int unsigned run_seed();
    int unsigned seed = 0;
    if ($value$plusargs("aou_seed=%d", seed) || $value$plusargs("ntb_random_seed=%d", seed) ||
        $value$plusargs("verilator+seed+%d", seed))
      return seed;
    if (!seed_warned)
      `uvm_info("aou_t1_draw", {"no seed: no +aou_seed, +ntb_random_seed or +verilator+seed+, ",
                                "so the per-seed draw uses seed 0, the same for every run"},
                UVM_NONE)
    seed_warned = 1'b1;
    return 0;
  endfunction

  function new(string name = "aou_t1_draw");
    string       scn = "";
    string       build_cfg = "";
    string       key;
    int unsigned seed;
    super.new(name);
    seed = run_seed();
    if (!$value$plusargs("aou_scenario=%s", scn)) void'($value$plusargs("UVM_TESTNAME=%s", scn));
    void'($value$plusargs("aou_config=%s", build_cfg));
    key = {scn, "/", build_cfg, "/", name};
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
