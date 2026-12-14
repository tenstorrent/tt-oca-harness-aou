// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
//==================================================
// VCS line, condition, branch and FSM exclusions applied by `make cov_report` (urg -elfile), for code
// that no stimulus can reach. Every item states why; DECISIONS.md D10 lists what may be
// excluded this way. Items are keyed by URG's module and block checksums: when the RTL
// around an item changes, URG reports the item as not applied and it must be reviewed.
// Refreshing after an RTL change: a cov_report urg.log with UCAPI-EL warnings (module checksum
// mismatch, invalid branch vector) names the stale module. Check in the RTL that each of its
// items is still the same dead code, then rerun that urg command, without -elfile, from an
// empty directory with `-dump full_exclusions line+branch+cond+fsm` added: it writes
// fullexclude_module.<metric> there, listing every item of every module with its current
// checksums, commented out. Copy the module's CHECKSUM line and each item's line from it, keep
// the annotations, and rerun until urg reports no UCAPI-EL warning.
// Format Version: 2
// ExclMode: default
//==================================================
//
// AOU_ACTIVATION_CTRL: the activation, deactivation and MsgCredit time-outs (#108).
// Each time-out error also raises the LinkError request (w_lp_linkerror_start), which is
// part of w_fsm_abort, and the abort arm comes first in every one of these blocks. So the
// later "time-out error clears the wait flag" arm can never be the one taken. The wait
// counters clear in the same cycle as their flag falls (the awaited message, an abort, or
// a time-out, which aborts), so their "flag low, counter still non-zero" self-clear arm is
// dead too. Behaviour is unaffected; the RTL could drop the six arms.
CHECKSUM: "4264263455 1265494517"
ANNOTATION: "ModuleName: AOU_ACTIVATION_CTRL"
MODULE: AOU_ACTIVATION_CTRL
ANNOTATION: "Dead since #108: an ActivateAck time-out also aborts, and the abort arm comes first"
Block 154 "28379061" "r_act_req_send <= 1'b0;"
ANNOTATION: "Dead since #108: the ActivateAck wait counter clears whenever its flag falls"
Block 163 "1724338646" "r_act_req_to_ack_cnt <= 'b0;"
ANNOTATION: "Dead since #108: a DeactivateAck time-out also aborts, and the abort arm comes first"
Block 175 "785941497" "r_deact_req_send <= 1'b0;"
ANNOTATION: "Dead since #108: the DeactivateAck wait counter clears whenever its flag falls"
Block 184 "2293006439" "r_deact_req_to_ack_cnt <= 'b0;"
ANNOTATION: "Dead since #108: a MsgCredit time-out also aborts, and the abort arm comes first"
Block 218 "2997847847" "r_act_ack_receive <= 1'b0;"
ANNOTATION: "Dead since #108: the MsgCredit wait counter clears whenever its flag falls"
Block 227 "4241821381" "r_act_act_to_msgcredit_cnt <= 'b0;"
CHECKSUM: "4264263455 25840806"
ANNOTATION: "ModuleName: AOU_ACTIVATION_CTRL"
MODULE: AOU_ACTIVATION_CTRL
ANNOTATION: "Dead since #108: an ActivateAck time-out also aborts, and the abort arm comes first"
Branch 21 "3310510294" "(~I_RESETN)" (4) "(~I_RESETN) 0,0,0,0,1"
ANNOTATION: "Dead since #108: the ActivateAck wait counter clears whenever its flag falls"
Branch 22 "1363868792" "(~I_RESETN)" (3) "(~I_RESETN) 0,0,0,1"
ANNOTATION: "Dead since #108: a DeactivateAck time-out also aborts, and the abort arm comes first"
Branch 23 "2169623557" "(~I_RESETN)" (4) "(~I_RESETN) 0,0,0,0,1"
ANNOTATION: "Dead since #108: the DeactivateAck wait counter clears whenever its flag falls"
Branch 24 "49472028" "(~I_RESETN)" (3) "(~I_RESETN) 0,0,0,1"
ANNOTATION: "Dead since #108: a MsgCredit time-out also aborts, and the abort arm comes first"
Branch 26 "4237687588" "(~I_RESETN)" (4) "(~I_RESETN) 0,0,0,0,1"
ANNOTATION: "Dead since #108: the MsgCredit wait counter clears whenever its flag falls"
Branch 27 "2125709549" "(~I_RESETN)" (3) "(~I_RESETN) 0,0,0,1"
//
// AOU_FDI_BRINGUP_CTRL: the bring-up FSM's L1 to Reset transition. The UCIe Adapter
// leaves L1 only through Retrain (UCIe r3.0 §10.2.6, Figure 10-19; §10.2.9 states it as "L1
// exit transitions the state machine through Retrain to Active", and only L2 exits through
// Reset), so pl_state_sts never goes from L1 straight to Reset. A link loss in L1 goes to
// LinkError, LinkReset or Disabled, which the FSM's other arms take.
CHECKSUM: "3229915601 3559343899"
ANNOTATION: "ModuleName: AOU_FDI_BRINGUP_CTRL"
MODULE: AOU_FDI_BRINGUP_CTRL
Fsm r_cur_st "3559343899"
ANNOTATION: "UCIe has no direct L1 to Reset: the Adapter leaves L1 through Retrain"
Transition ST_L1->ST_RESET "256->1"
//
// AOU_ERROR_INFO: the debug error-info window, a four-entry FIFO of error responses read
// and popped over AXI through the RP's 1xN mux. Two conditions and one branch arm are
// dead because of how the FIFO pointers and the mux work.
// - The FIFO never holds more than four entries, so the next write pointer can equal the
//   read pointer only when the FIFO holds three entries or is full, and then the wrap bits
//   differ. "Pointers equal, same wrap" would need seven entries. Since a full FIFO makes
//   the both-errors test true, the arm taken when it is false never sees a full FIFO.
// - The mux drives RREADY to the window only while its own count of reads outstanding at
//   the window is non-zero. The window keeps RVALID high for exactly as long, so RREADY
//   never meets a low RVALID.
CHECKSUM: "358194277 3164339724"
ANNOTATION: "ModuleName: AOU_ERROR_INFO"
MODULE: AOU_ERROR_INFO
ANNOTATION: "Next write pointer equal to the read pointer with the same wrap bit needs seven entries; the FIFO holds four"
Condition 20 "3083136076" "((nxt_w_ptr_1 == r_ptr) && (nxt_w_ex_ptr_1 != r_ex_ptr)) 1 -1" (2 "10")
ANNOTATION: "The mux gates RREADY by its own count of reads outstanding at the window, which matches RVALID"
Condition 41 "2248333721" "(O_S_RVALID && I_S_RREADY) 1 -1" (1 "01")
CHECKSUM: "358194277 3575862221"
ANNOTATION: "ModuleName: AOU_ERROR_INFO"
MODULE: AOU_ERROR_INFO
ANNOTATION: "A full FIFO makes the both-errors test true, so its other arm never sees a full FIFO"
Branch 6 "2008515303" "(!I_RESETN)" (4) "(!I_RESETN) 0,1,0,-,0"
