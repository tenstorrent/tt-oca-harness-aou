// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// The paths a test has given up on until their reset (docs/DECISIONS.md
// D22). After illegal input a test injects on purpose (a stray AXI response from a
// local subordinate or from the remote die, an out-of-protocol activation message),
// the DUT owes only the detection and report the documents define, plus recovery on
// the reset that ends the window. The checkers that judge the affected path stand
// down in between (docs/AOU_TB_ARCH.adoc lists them and the few left on); every
// other path stays exact.
//
// This is the bench's one stand-down mechanism for that case. aou_t1_env::give_up()
// sets a path here, and aou_t1_env::reset_flush() clears every path at the next
// core reset (I_RESETN or AOU_SW_RESET, which also resets the local AXI agents).
// The checkers and agents that judge such a path (docs/AOU_TB_ARCH.adoc lists them)
// ask off() before they judge, and report a broken rule through report(), which
// logs it instead while the path is off, and counts it in the rule ledger through
// fire(), which skips it then. The macros `AOU_UJ_ERROR and `AOU_UJ_RULE_ERROR
// (aou_macros.svh) call report() with the caller's file and line, the second also
// counting the rule. State is static, one set per simulation like aou_rule_log; a
// query is an array read.
//
// Paths, each indexed by an RP number:
//   AOU_UJ_M:      DUT RP r's M port (its local subordinate and the bursts it carries).
//   AOU_UJ_M_PEER: remote plane p, whose requests land on a given-up M port: the
//                  remote die's view of that RP's responses.
//   AOU_UJ_S:      DUT RP r's S port (its local manager and the responses it gets).
//   AOU_UJ_LINK:   the activation handshake (index 0): the DUT reaching DISABLED only
//                  after the remote die's DeactivateAck, INT_ACTIVATE_START in DISABLED
//                  for a request without a response, and the out-of-sequence rule, which
//                  the injected message itself breaks.
typedef enum int {AOU_UJ_M, AOU_UJ_M_PEER, AOU_UJ_S, AOU_UJ_LINK, AOU_UJ_NONE} aou_uj_path_e;

class aou_unjudged;
  protected static bit [7:0] off_v[4];   // per path, below AOU_UJ_NONE

  // Stops judging path p (index i) until the next core reset.
  static function void give_up(aou_uj_path_e p, int unsigned i = 0);
    if (p != AOU_UJ_NONE && i < 8) off_v[p][i] = 1'b1;
  endfunction

  // Path p (index i) is not judged now. AOU_UJ_NONE (a port outside the DUT's
  // AXI ports, e.g. an agent self-test) is always judged.
  static function bit off(aou_uj_path_e p, int unsigned i = 0);
    return p != AOU_UJ_NONE && i < 8 && off_v[p][i];
  endfunction

  // Some index of path p is not judged now.
  static function bit any(aou_uj_path_e p);
    return p != AOU_UJ_NONE && off_v[p] != '0;
  endfunction

  // The core reset that ends every window.
  static function void clear();
    foreach (off_v[p]) off_v[p] = '0;
  endfunction

  // Counts a broken rule in the rule ledger (aou_rule_log::fire()) only while
  // path p (index i) is judged: an event in a window is not evidence that the
  // checker caught a DUT error.
  static function void fire(string rule, string who, aou_uj_path_e p, int unsigned i);
    if (!off(p, i)) aou_rule_log::fire(rule, who);
  endfunction

  // A broken rule on path p (index i): a UVM_ERROR from who, or only a log line
  // while the path is not judged; file and line name the caller. A rule name
  // other than "" is also counted through fire().
  static function void report(uvm_pkg::uvm_report_object who, aou_uj_path_e p, int unsigned i,
                              string msg, string rule = "", string file = "", int line = 0);
    string id = who.get_type_name();
    if (rule != "") fire(rule, id, p, i);
    if (off(p, i))
      who.uvm_report_info(id, {"not judged (path given up until its reset): ", msg},
                          uvm_pkg::UVM_LOW, file, line);
    else
      who.uvm_report_error(id, msg, uvm_pkg::UVM_NONE, file, line);
  endfunction
endclass
