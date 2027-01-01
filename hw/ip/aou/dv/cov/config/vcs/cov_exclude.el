// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
//==================================================
// VCS line, condition, branch and FSM exclusions applied by `make cov_report` (urg -elfile), for code
// that no stimulus can reach. Every item states why; DECISIONS.md D10 lists what may be
// excluded this way. Items are keyed by URG's checksums (below), so after an RTL change URG may
// skip an item with a UCAPI-EL warning, or move it without a warning to another object with the
// same statement: review the items of every module whose RTL changed.
// Refreshing after an RTL change: rerun the urg command of a cov_report urg.log, without -elfile,
// from an empty directory with `-dump full_exclusions line+branch+cond+fsm` added: it writes
// fullexclude_module.<metric> there, listing every item of every module with its current
// checksums, commented out. Do this for every build. A block is stale when no dump holds its
// CHECKSUM line. The UCAPI-EL warnings of a urg.log don't tell: a build without a block's variant
// gives the same ones. Check in the RTL that each item of a stale block is still the same dead
// code, then copy the CHECKSUM line and each item's line from the dump of a build with that
// variant, except the item checksum "1" described below, and keep the annotations.
// Modules whose shape depends on a parameter (AOU_AGGREGATOR, the asymmetric-RP arbiters,
// AOU_ID_REMAPPER, AOU_RX_CORE, AOU_TX_AXI_BUFFER, AOU_TX_QOS_ARBITER) carry one block per
// variant. A CHECKSUM line holds the module's checksum and the variant's checksum for that
// metric; each item holds its number and its item checksum, a hash of its statement or branch.
// URG applies an item by its number, without checking its item checksum, only in a variant whose
// checksum matches its block.
// In a build with one variant of a module, every block of the module is compared with it. In a
// build with several, a block under the plain module name is compared with the first variant URG
// lists only, and a block whose MODULE line names a variant exactly as URG's dump writes it
// (parameters and trailing space included) is compared with that variant. Everywhere else URG
// looks the item up by its item checksum: it excludes the one object with that checksum without
// a warning, or skips the item with a UCAPI-EL warning when no object or more than one has it.
// So these warnings are expected in a build without the variant or the module, and an item
// lands on the same statement in every variant that holds that statement once. That is right
// for code dead in all of them. An item whose statement is dead in its variant but live in
// another names its variant exactly and carries the item checksum "1", which matches no object;
// keep that "1" when refreshing.
// A merge of several configurations by module definition (urg -flex_merge code_union) gives a
// module with several variants a merged checksum of its own, so there every item of its blocks
// goes through the lookup, and an item whose statement the merged module holds more than once
// is skipped. Check such a merge against the per-configuration reports made with this file:
// every object it excludes must be excluded in at least one of them.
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
// The default arms of the state decode and of the invalid-message decode are dead as well: the
// state register is one-hot, resets to DISABLED and only loads one of the four named states.
CHECKSUM: "3304282705 1265494517"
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
ANNOTATION: "Dead default: the one-hot state register only ever holds DISABLED, ACTIVATE, ENABLED or DEACTIVATE, and each has its own arm"
Block 135 "3821426905" "w_nxt_st = DISABLED;"
ANNOTATION: "Dead default: the one-hot state register only ever holds the four named states, and each has its own arm"
Block 208 "1321379311" "w_invalid_msgtype = 1'b0;"
CHECKSUM: "3304282705 25840806"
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
ANNOTATION: "Dead default: the one-hot state register only ever holds DISABLED, ACTIVATE, ENABLED or DEACTIVATE, and each has its own arm"
Branch 19 "3260371066" "r_cur_st" (12) "r_cur_st default,-,-,-,-,-,-,-,-"
ANNOTATION: "Dead default: the one-hot state register only ever holds the four named states, and each has its own arm"
Branch 25 "4223081920" "r_cur_st" (12) "r_cur_st default,-,-,-,-,-,-,-,-"
//
// AOU_FDI_BRINGUP_CTRL: the bring-up FSM's L1 to Reset transition. The UCIe Adapter
// leaves L1 only through Retrain (UCIe r3.0 §10.2.6, Figure 10-19; §10.2.9 states it as "L1
// exit transitions the state machine through Retrain to Active", and only L2 exits through
// Reset), so pl_state_sts never goes from L1 straight to Reset. A link loss in L1 goes to
// LinkError, LinkReset or Disabled, which the FSM's other arms take. Only a hard reset of
// the Adapter alone would get there (§10.3.3.1: Reset is also entered when the interface
// reset is released), which is no normal scenario.
// The same arc is excluded as the line and branch of its next-state arm. The default arms of
// the next-state, lp_state_req and FSM-state decodes are dead: the state register is one-hot,
// resets to ST_RESET and only loads one of its eleven named states.
CHECKSUM: "1972877196 3559343899"
ANNOTATION: "ModuleName: AOU_FDI_BRINGUP_CTRL"
MODULE: AOU_FDI_BRINGUP_CTRL
Fsm r_cur_st "3559343899"
ANNOTATION: "UCIe has no direct L1 to Reset: the Adapter leaves L1 through Retrain"
Transition ST_L1->ST_RESET "256->1"
CHECKSUM: "1972877196 2734354855"
ANNOTATION: "ModuleName: AOU_FDI_BRINGUP_CTRL"
MODULE: AOU_FDI_BRINGUP_CTRL
ANNOTATION: "UCIe has no direct L1 to Reset: the Adapter leaves L1 through Retrain"
Block 81 "3796241963" "w_nxt_st = ST_RESET;"
ANNOTATION: "Dead default: the one-hot state register only ever holds a named state, and each has its own arm"
Block 93 "356631463" "w_nxt_st = ST_RESET;"
ANNOTATION: "Dead default: the one-hot state register only ever holds a named state, and each has its own arm"
Block 109 "252000244" "O_LP_STATE_REQ = FDI_REQ_NOP;"
ANNOTATION: "Dead default: the one-hot state register only ever holds a named state, and each has its own arm"
Block 158 "2049785804" "O_FSM_STATE = FDI_ST_RESET;"
CHECKSUM: "1972877196 3322802508"
ANNOTATION: "ModuleName: AOU_FDI_BRINGUP_CTRL"
MODULE: AOU_FDI_BRINGUP_CTRL
ANNOTATION: "UCIe has no direct L1 to Reset: the Adapter leaves L1 through Retrain"
Branch 2 "1858772153" "r_cur_st" (38) "r_cur_st ST_L1 ,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,0,0,0,0,1,-,-,-,-"
ANNOTATION: "Dead default: the one-hot state register only ever holds a named state, and each has its own arm"
Branch 2 "1858772153" "r_cur_st" (46) "r_cur_st default,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-"
ANNOTATION: "Dead default: the one-hot state register only ever holds a named state, and each has its own arm"
Branch 4 "888130055" "r_cur_st" (12) "r_cur_st default,-"
ANNOTATION: "Dead default: the one-hot state register only ever holds a named state, and each has its own arm"
Branch 14 "2376160075" "r_cur_st" (12) "r_cur_st default,-"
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
//
// AOU_AGGREGATOR: the default arms of the AWSIZE decode and of the 1024-bit ARSIZE decode, which
// list all eight AxSIZE values. (On narrower ports the ARSIZE default takes sizes wider than the
// port: only illegal AXI reaches it, so it stays a hole.) Each port width builds a different
// module variant, hence one block per checksum.
CHECKSUM: "4115366552 2505258833"
ANNOTATION: "ModuleName: AOU_AGGREGATOR"
MODULE: AOU_AGGREGATOR
ANNOTATION: "Dead default: the eight arms cover every value of the 3-bit AWSIZE"
Block 54 "601155572" "size_in_bytes = 8'b0;"
CHECKSUM: "4115366552 783639418"
ANNOTATION: "ModuleName: AOU_AGGREGATOR"
MODULE: AOU_AGGREGATOR
ANNOTATION: "Dead default: the eight arms cover every value of the 3-bit AWSIZE"
Block 60 "601155572" "size_in_bytes = 8'b0;"
// The 1024-bit ARSIZE default line. Narrower ports hold the same statement, which only an illegal
// ARSIZE reaches there, so this item names the 1024-bit variant exactly as URG's dump writes it
// (keep the trailing space) and carries the item checksum "1", which matches no object: URG
// applies it in that variant only (header). The variant's name holds the M port's read limit, so
// each limit (32, 37, 48) has a block of its own. Do not refresh "1" from a dump: the dump
// writes the real checksum, which would exclude the same statement on the narrower ports again. The
// branch item below needs no such care: only the 1024-bit ARSIZE case lists all eight values, so no
// other variant holds that branch.
CHECKSUM: "4115366552 783639418"
ANNOTATION: "ModuleName: AOU_AGGREGATOR ( parameter DATA_WD=1024,ADDR_WD=64,ID_WD=10,STRB_WD=128,LEN_WD=8,DATA_BYTE=128,RD_MO_CNT=32,ADDR_OFF_WD=7,AOU_AGG_AWCH_PAYLOAD_WD=115,AOU_AGG_WCH_PAYLOAD_WD=1169 ) "
MODULE: AOU_AGGREGATOR ( parameter DATA_WD=1024,ADDR_WD=64,ID_WD=10,STRB_WD=128,LEN_WD=8,DATA_BYTE=128,RD_MO_CNT=32,ADDR_OFF_WD=7,AOU_AGG_AWCH_PAYLOAD_WD=115,AOU_AGG_WCH_PAYLOAD_WD=1169 ) 
ANNOTATION: "Dead default: on a 1024-bit port the eight arms cover every value of the 3-bit ARSIZE"
Block 99 "1" "w_aggregator_araddr_align = '0;"
CHECKSUM: "4115366552 783639418"
ANNOTATION: "ModuleName: AOU_AGGREGATOR ( parameter DATA_WD=1024,ADDR_WD=64,ID_WD=10,STRB_WD=128,LEN_WD=8,DATA_BYTE=128,RD_MO_CNT=37,ADDR_OFF_WD=7,AOU_AGG_AWCH_PAYLOAD_WD=115,AOU_AGG_WCH_PAYLOAD_WD=1169 ) "
MODULE: AOU_AGGREGATOR ( parameter DATA_WD=1024,ADDR_WD=64,ID_WD=10,STRB_WD=128,LEN_WD=8,DATA_BYTE=128,RD_MO_CNT=37,ADDR_OFF_WD=7,AOU_AGG_AWCH_PAYLOAD_WD=115,AOU_AGG_WCH_PAYLOAD_WD=1169 ) 
ANNOTATION: "Dead default: on a 1024-bit port the eight arms cover every value of the 3-bit ARSIZE"
Block 99 "1" "w_aggregator_araddr_align = '0;"
CHECKSUM: "4115366552 783639418"
ANNOTATION: "ModuleName: AOU_AGGREGATOR ( parameter DATA_WD=1024,ADDR_WD=64,ID_WD=10,STRB_WD=128,LEN_WD=8,DATA_BYTE=128,RD_MO_CNT=48,ADDR_OFF_WD=7,AOU_AGG_AWCH_PAYLOAD_WD=115,AOU_AGG_WCH_PAYLOAD_WD=1169 ) "
MODULE: AOU_AGGREGATOR ( parameter DATA_WD=1024,ADDR_WD=64,ID_WD=10,STRB_WD=128,LEN_WD=8,DATA_BYTE=128,RD_MO_CNT=48,ADDR_OFF_WD=7,AOU_AGG_AWCH_PAYLOAD_WD=115,AOU_AGG_WCH_PAYLOAD_WD=1169 ) 
ANNOTATION: "Dead default: on a 1024-bit port the eight arms cover every value of the 3-bit ARSIZE"
Block 99 "1" "w_aggregator_araddr_align = '0;"
CHECKSUM: "4115366552 4218989418"
ANNOTATION: "ModuleName: AOU_AGGREGATOR"
MODULE: AOU_AGGREGATOR
ANNOTATION: "Dead default: the eight arms cover every value of the 3-bit AWSIZE"
Block 57 "601155572" "size_in_bytes = 8'b0;"
CHECKSUM: "4115366552 394316206"
ANNOTATION: "ModuleName: AOU_AGGREGATOR"
MODULE: AOU_AGGREGATOR
ANNOTATION: "Dead default: the eight arms cover every value of the 3-bit AWSIZE"
Branch 45 "2063382849" "w_s_awsize_mux" (8) "w_s_awsize_mux default"
CHECKSUM: "4115366552 2685719967"
ANNOTATION: "ModuleName: AOU_AGGREGATOR"
MODULE: AOU_AGGREGATOR
ANNOTATION: "Dead default: the eight arms cover every value of the 3-bit AWSIZE"
Branch 141 "2063382849" "w_s_awsize_mux" (8) "w_s_awsize_mux default"
ANNOTATION: "Dead default: on a 1024-bit port the eight arms cover every value of the 3-bit ARSIZE"
Branch 149 "1803434087" "I_S_ARSIZE" (8) "I_S_ARSIZE default"
CHECKSUM: "4115366552 1491313384"
ANNOTATION: "ModuleName: AOU_AGGREGATOR"
MODULE: AOU_AGGREGATOR
ANNOTATION: "Dead default: the eight arms cover every value of the 3-bit AWSIZE"
Branch 77 "2063382849" "w_s_awsize_mux" (8) "w_s_awsize_mux default"
//
// AOU_ASYMMETRIC_QOS_CURRENT_ARBITER: the default arm of the grant decode, for 4, 3 and 2 RPs.
// The arbiter's grant register resets one-hot and loads only when a request is present. Both
// next-grant sources are then one-hot: the round-robin arbiter grants a requester, and every
// request carries priority 1, 2 or 3 (AOU_ASYMMETRIC_RP_PROC maps both modes to non-zero), so the
// QoS candidate set is never empty. The grant is never zero or multi-hot.
CHECKSUM: "736606284 2446201115"
ANNOTATION: "ModuleName: AOU_ASYMMETRIC_QOS_CURRENT_ARBITER"
MODULE: AOU_ASYMMETRIC_QOS_CURRENT_ARBITER
ANNOTATION: "Dead default: the grant register is one-hot from reset and only loads a one-hot next grant (requests always carry a non-zero priority)"
Block 12 "2703009158" "O_GRANT_NEXT = '0;"
CHECKSUM: "736606284 2684059434"
ANNOTATION: "ModuleName: AOU_ASYMMETRIC_QOS_CURRENT_ARBITER"
MODULE: AOU_ASYMMETRIC_QOS_CURRENT_ARBITER
ANNOTATION: "Dead default: the grant register is one-hot from reset and only loads a one-hot next grant (requests always carry a non-zero priority)"
Block 38 "2703009158" "O_GRANT_NEXT = '0;"
CHECKSUM: "736606284 806516894"
ANNOTATION: "ModuleName: AOU_ASYMMETRIC_QOS_CURRENT_ARBITER"
MODULE: AOU_ASYMMETRIC_QOS_CURRENT_ARBITER
ANNOTATION: "Dead default: the grant register is one-hot from reset and only loads a one-hot next grant (requests always carry a non-zero priority)"
Block 23 "2703009158" "O_GRANT_NEXT = '0;"
CHECKSUM: "736606284 1343970128"
ANNOTATION: "ModuleName: AOU_ASYMMETRIC_QOS_CURRENT_ARBITER"
MODULE: AOU_ASYMMETRIC_QOS_CURRENT_ARBITER
ANNOTATION: "Dead default: the grant register is one-hot from reset and only loads a one-hot next grant (requests always carry a non-zero priority)"
Branch 0 "3240979033" "I_GRANT" (6) "I_GRANT default,-,-,-,-"
CHECKSUM: "736606284 405080759"
ANNOTATION: "ModuleName: AOU_ASYMMETRIC_QOS_CURRENT_ARBITER"
MODULE: AOU_ASYMMETRIC_QOS_CURRENT_ARBITER
ANNOTATION: "Dead default: the grant register is one-hot from reset and only loads a one-hot next grant (requests always carry a non-zero priority)"
Branch 0 "461547397" "I_GRANT" (20) "I_GRANT default,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-,-"
CHECKSUM: "736606284 429941022"
ANNOTATION: "ModuleName: AOU_ASYMMETRIC_QOS_CURRENT_ARBITER"
MODULE: AOU_ASYMMETRIC_QOS_CURRENT_ARBITER
ANNOTATION: "Dead default: the grant register is one-hot from reset and only loads a one-hot next grant (requests always carry a non-zero priority)"
Branch 0 "190393680" "I_GRANT" (12) "I_GRANT default,-,-,-,-,-,-,-,-,-"
//
// AOU_ASYMMETRIC_RP_QOS_ARBITER: the arbitration-mode decode lists all four 2-bit values.
CHECKSUM: "4248439016 1140450374"
ANNOTATION: "ModuleName: AOU_ASYMMETRIC_RP_QOS_ARBITER"
MODULE: AOU_ASYMMETRIC_RP_QOS_ARBITER
ANNOTATION: "Dead default: the four arms cover every value of the 2-bit arbitration mode"
Block 11 "1818418654" "w_grant_next = w_grant_rr_next;"
CHECKSUM: "4248439016 1821847017"
ANNOTATION: "ModuleName: AOU_ASYMMETRIC_RP_QOS_ARBITER"
MODULE: AOU_ASYMMETRIC_RP_QOS_ARBITER
ANNOTATION: "Dead default: the four arms cover every value of the 2-bit arbitration mode"
Block 11 "1818418654" "w_grant_next = w_grant_rr_next;"
CHECKSUM: "4248439016 2936347676"
ANNOTATION: "ModuleName: AOU_ASYMMETRIC_RP_QOS_ARBITER"
MODULE: AOU_ASYMMETRIC_RP_QOS_ARBITER
ANNOTATION: "Dead default: the four arms cover every value of the 2-bit arbitration mode"
Block 11 "1818418654" "w_grant_next = w_grant_rr_next;"
CHECKSUM: "4248439016 4232280309"
ANNOTATION: "ModuleName: AOU_ASYMMETRIC_RP_QOS_ARBITER"
MODULE: AOU_ASYMMETRIC_RP_QOS_ARBITER
ANNOTATION: "Dead default: the four arms cover every value of the 2-bit arbitration mode"
Branch 3 "1581080027" "I_ARB_MODE" (4) "I_ARB_MODE default"
//
// AOU_AXI_SPLIT_ADDRGEN: both AxSIZE decodes list all eight 3-bit values; the 'x default only
// catches an X or Z select. (The 64 B and 128 B arms on narrower ports are structural and stay.)
CHECKSUM: "1768642071 84001526"
ANNOTATION: "ModuleName: AOU_AXI_SPLIT_ADDRGEN"
MODULE: AOU_AXI_SPLIT_ADDRGEN
ANNOTATION: "Dead default: the eight arms cover every value of the 3-bit AxSIZE"
Block 10 "909379551" "r_addr_offset = {12 {1'bx}};"
ANNOTATION: "Dead default: the eight arms cover every value of the 3-bit AxSIZE"
Block 20 "2641737667" "O_AXI_AXADDR = {12 {1'bx}};"
CHECKSUM: "1768642071 3894811643"
ANNOTATION: "ModuleName: AOU_AXI_SPLIT_ADDRGEN"
MODULE: AOU_AXI_SPLIT_ADDRGEN
ANNOTATION: "Dead default: the eight arms cover every value of the 3-bit AxSIZE"
Branch 0 "3378938686" "I_AXI_AXSIZE" (8) "I_AXI_AXSIZE default"
ANNOTATION: "Dead default: the eight arms cover every value of the 3-bit AxSIZE"
Branch 1 "345280681" "I_AXI_AXSIZE" (8) "I_AXI_AXSIZE default"
//
// AOU_ID_REMAPPER: two rows of the "request accepted" test (valid, map ready and READY) of the
// two reservation flags. "Valid, map ready, READY low" is the condition of the `if` just before
// it, which always takes it. "Valid, map not ready, READY high" can't occur: AOU_ASYMMETRIC_RP_PROC
// gives the remapper a VALID only on a merged port, and drives that port's READY as the mux's
// READY ANDed with the map's ready. One block per variant (two RPs; two RPs with 21 requests per
// S port; three or four RPs; four RPs with a limit of its own per S port and direction). The last
// is one build with eight variants, 18 to 30 requests, so its blocks name their variant.
// Four of those (19, 21, 25 and 30) are write tables only, with I_R_LAST tied to 1, so "response
// accepted, not the last beat" can't occur there. It stays a hole in that build's report: an item
// for it lands on a live condition in the merge of all configurations.
CHECKSUM: "1824310969 3940501065"
ANNOTATION: "ModuleName: AOU_ID_REMAPPER"
MODULE: AOU_ID_REMAPPER
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
CHECKSUM: "1824310969 235197057"
ANNOTATION: "ModuleName: AOU_ID_REMAPPER"
MODULE: AOU_ID_REMAPPER
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
CHECKSUM: "1824310969 1309103559"
ANNOTATION: "ModuleName: AOU_ID_REMAPPER"
MODULE: AOU_ID_REMAPPER
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
CHECKSUM: "1824310969 3045097141"
ANNOTATION: "ModuleName: AOU_ID_REMAPPER ( parameter WID_WD=10,NID_WD=8,MO_NUM=18,MO_CNT_WD=5,MAP_TABLE_ENTRY_NUM=18,MAP_TABLE_IDX_WD=5 ) "
MODULE: AOU_ID_REMAPPER ( parameter WID_WD=10,NID_WD=8,MO_NUM=18,MO_CNT_WD=5,MAP_TABLE_ENTRY_NUM=18,MAP_TABLE_IDX_WD=5 ) 
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
CHECKSUM: "1824310969 1448020677"
ANNOTATION: "ModuleName: AOU_ID_REMAPPER ( parameter WID_WD=10,NID_WD=8,MO_NUM=19,MO_CNT_WD=5,MAP_TABLE_ENTRY_NUM=19,MAP_TABLE_IDX_WD=5 ) "
MODULE: AOU_ID_REMAPPER ( parameter WID_WD=10,NID_WD=8,MO_NUM=19,MO_CNT_WD=5,MAP_TABLE_ENTRY_NUM=19,MAP_TABLE_IDX_WD=5 ) 
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
CHECKSUM: "1824310969 792390805"
ANNOTATION: "ModuleName: AOU_ID_REMAPPER ( parameter WID_WD=10,NID_WD=8,MO_NUM=21,MO_CNT_WD=5,MAP_TABLE_ENTRY_NUM=21,MAP_TABLE_IDX_WD=5 ) "
MODULE: AOU_ID_REMAPPER ( parameter WID_WD=10,NID_WD=8,MO_NUM=21,MO_CNT_WD=5,MAP_TABLE_ENTRY_NUM=21,MAP_TABLE_IDX_WD=5 ) 
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
CHECKSUM: "1824310969 661838186"
ANNOTATION: "ModuleName: AOU_ID_REMAPPER ( parameter WID_WD=10,NID_WD=8,MO_NUM=23,MO_CNT_WD=5,MAP_TABLE_ENTRY_NUM=23,MAP_TABLE_IDX_WD=5 ) "
MODULE: AOU_ID_REMAPPER ( parameter WID_WD=10,NID_WD=8,MO_NUM=23,MO_CNT_WD=5,MAP_TABLE_ENTRY_NUM=23,MAP_TABLE_IDX_WD=5 ) 
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
CHECKSUM: "1824310969 2275894686"
ANNOTATION: "ModuleName: AOU_ID_REMAPPER ( parameter WID_WD=10,NID_WD=8,MO_NUM=25,MO_CNT_WD=5,MAP_TABLE_ENTRY_NUM=25,MAP_TABLE_IDX_WD=5 ) "
MODULE: AOU_ID_REMAPPER ( parameter WID_WD=10,NID_WD=8,MO_NUM=25,MO_CNT_WD=5,MAP_TABLE_ENTRY_NUM=25,MAP_TABLE_IDX_WD=5 ) 
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
CHECKSUM: "1824310969 806790781"
ANNOTATION: "ModuleName: AOU_ID_REMAPPER ( parameter WID_WD=10,NID_WD=8,MO_NUM=27,MO_CNT_WD=5,MAP_TABLE_ENTRY_NUM=27,MAP_TABLE_IDX_WD=5 ) "
MODULE: AOU_ID_REMAPPER ( parameter WID_WD=10,NID_WD=8,MO_NUM=27,MO_CNT_WD=5,MAP_TABLE_ENTRY_NUM=27,MAP_TABLE_IDX_WD=5 ) 
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
CHECKSUM: "1824310969 3622975780"
ANNOTATION: "ModuleName: AOU_ID_REMAPPER ( parameter WID_WD=10,NID_WD=8,MO_NUM=29,MO_CNT_WD=5,MAP_TABLE_ENTRY_NUM=29,MAP_TABLE_IDX_WD=5 ) "
MODULE: AOU_ID_REMAPPER ( parameter WID_WD=10,NID_WD=8,MO_NUM=29,MO_CNT_WD=5,MAP_TABLE_ENTRY_NUM=29,MAP_TABLE_IDX_WD=5 ) 
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
CHECKSUM: "1824310969 3338288887"
ANNOTATION: "ModuleName: AOU_ID_REMAPPER ( parameter WID_WD=10,NID_WD=8,MO_NUM=30,MO_CNT_WD=5,MAP_TABLE_ENTRY_NUM=30,MAP_TABLE_IDX_WD=5 ) "
MODULE: AOU_ID_REMAPPER ( parameter WID_WD=10,NID_WD=8,MO_NUM=30,MO_CNT_WD=5,MAP_TABLE_ENTRY_NUM=30,MAP_TABLE_IDX_WD=5 ) 
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 2 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
ANNOTATION: "A merged port's READY includes the map's ready, so READY is never high while the map is not ready"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (2 "101")
ANNOTATION: "Valid, map ready and READY low is the earlier if's condition, which always takes it"
Condition 4 "1566332211" "(I_AR_VALID && O_AR_MAP_READY && I_AR_READY) 1 -1" (3 "110")
//
// AOU_RX_CORE: two message-decoding conditions whose missing rows can't occur.
// - The ActivateReq length test (f_is_act_req) is called only from the Misc arm of the
//   message-length decode, so its message-type term is always true.
// - The Activation output reads the first Misc of the first half flit (lane 1). That lane is
//   always valid unless its message is a CrdtGrant in the last granule, so "Activation, lane not
//   valid" can't occur.
// Also dead but not listed: CrdtGrant-valid of Misc lane 0 with another Misc operation (lane 0
// replays the saved granule of a straddling Misc, and only a CrdtGrant straddles): its condition
// number differs between variants (see the header).
// Not excluded, because illegal input reaches them (D10): a Misc other than a CrdtGrant in the
// last granule or in the second half flit (an Activation message goes only at G0, AoU v0.8
// 4.4), and a straddled ReadReq left over by a link down that software follows with no
// AOU_SW_RESET.
// One block per variant (FDI width and RP count).
CHECKSUM: "2702887194 2003248612"
ANNOTATION: "ModuleName: AOU_RX_CORE"
MODULE: AOU_RX_CORE
ANNOTATION: "Called only from the MSG_MISC arm of the length decode: the message type is always Misc"
Condition 1 "3002353940" "((g[7:4] == packet_def_pkg::MSG_MISC) & (g[3:1] == MISC_OP_ACTIVATION) & ({g[0], g[15:13]} == packet_def_pkg::ACTOP_ACTIVATE_REQ)) 1 -1" (1 "011")
ANNOTATION: "Called only from the MSG_MISC arm of the length decode: the message type is always Misc"
Condition 2 "316560448" "(g[7:4] == packet_def_pkg::MSG_MISC) 1 -1" (1 "0")
ANNOTATION: "Lane 1 holds an Activation message only when it is valid: only a CrdtGrant in the last granule is held back"
Condition 39 "2822065051" "(w_misc_lane_valid[1] & (w_misc_activation_packet.misc_op == MISC_OP_ACTIVATION)) 1 -1" (1 "01")
CHECKSUM: "2702887194 2259058489"
ANNOTATION: "ModuleName: AOU_RX_CORE"
MODULE: AOU_RX_CORE
ANNOTATION: "Called only from the MSG_MISC arm of the length decode: the message type is always Misc"
Condition 1 "3002353940" "((g[7:4] == packet_def_pkg::MSG_MISC) & (g[3:1] == MISC_OP_ACTIVATION) & ({g[0], g[15:13]} == packet_def_pkg::ACTOP_ACTIVATE_REQ)) 1 -1" (1 "011")
ANNOTATION: "Called only from the MSG_MISC arm of the length decode: the message type is always Misc"
Condition 2 "316560448" "(g[7:4] == packet_def_pkg::MSG_MISC) 1 -1" (1 "0")
ANNOTATION: "Lane 1 holds an Activation message only when it is valid: only a CrdtGrant in the last granule is held back"
Condition 39 "2822065051" "(w_misc_lane_valid[1] & (w_misc_activation_packet.misc_op == MISC_OP_ACTIVATION)) 1 -1" (1 "01")
CHECKSUM: "2702887194 3083895113"
ANNOTATION: "ModuleName: AOU_RX_CORE"
MODULE: AOU_RX_CORE
ANNOTATION: "Called only from the MSG_MISC arm of the length decode: the message type is always Misc"
Condition 1 "3002353940" "((g[7:4] == packet_def_pkg::MSG_MISC) & (g[3:1] == MISC_OP_ACTIVATION) & ({g[0], g[15:13]} == packet_def_pkg::ACTOP_ACTIVATE_REQ)) 1 -1" (1 "011")
ANNOTATION: "Called only from the MSG_MISC arm of the length decode: the message type is always Misc"
Condition 2 "316560448" "(g[7:4] == packet_def_pkg::MSG_MISC) 1 -1" (1 "0")
ANNOTATION: "Lane 1 holds an Activation message only when it is valid: only a CrdtGrant in the last granule is held back"
Condition 39 "2822065051" "(w_misc_lane_valid[1] & (w_misc_activation_packet.misc_op == MISC_OP_ACTIVATION)) 1 -1" (1 "01")
CHECKSUM: "2702887194 2208370394"
ANNOTATION: "ModuleName: AOU_RX_CORE"
MODULE: AOU_RX_CORE
ANNOTATION: "Called only from the MSG_MISC arm of the length decode: the message type is always Misc"
Condition 1 "3002353940" "((g[7:4] == packet_def_pkg::MSG_MISC) & (g[3:1] == MISC_OP_ACTIVATION) & ({g[0], g[15:13]} == packet_def_pkg::ACTOP_ACTIVATE_REQ)) 1 -1" (1 "011")
ANNOTATION: "Called only from the MSG_MISC arm of the length decode: the message type is always Misc"
Condition 2 "316560448" "(g[7:4] == packet_def_pkg::MSG_MISC) 1 -1" (1 "0")
ANNOTATION: "Lane 1 holds an Activation message only when it is valid: only a CrdtGrant in the last granule is held back"
Condition 39 "2822065051" "(w_misc_lane_valid[1] & (w_misc_activation_packet.misc_op == MISC_OP_ACTIVATION)) 1 -1" (1 "01")
CHECKSUM: "2702887194 1641974669"
ANNOTATION: "ModuleName: AOU_RX_CORE"
MODULE: AOU_RX_CORE
ANNOTATION: "Called only from the MSG_MISC arm of the length decode: the message type is always Misc"
Condition 1 "3002353940" "((g[7:4] == packet_def_pkg::MSG_MISC) & (g[3:1] == MISC_OP_ACTIVATION) & ({g[0], g[15:13]} == packet_def_pkg::ACTOP_ACTIVATE_REQ)) 1 -1" (1 "011")
ANNOTATION: "Called only from the MSG_MISC arm of the length decode: the message type is always Misc"
Condition 2 "316560448" "(g[7:4] == packet_def_pkg::MSG_MISC) 1 -1" (1 "0")
ANNOTATION: "Lane 1 holds an Activation message only when it is valid: only a CrdtGrant in the last granule is held back"
Condition 39 "2822065051" "(w_misc_lane_valid[1] & (w_misc_activation_packet.misc_op == MISC_OP_ACTIVATION)) 1 -1" (1 "01")
CHECKSUM: "2702887194 3653494039"
ANNOTATION: "ModuleName: AOU_RX_CORE"
MODULE: AOU_RX_CORE
ANNOTATION: "Called only from the MSG_MISC arm of the length decode: the message type is always Misc"
Condition 1 "3002353940" "((g[7:4] == packet_def_pkg::MSG_MISC) & (g[3:1] == MISC_OP_ACTIVATION) & ({g[0], g[15:13]} == packet_def_pkg::ACTOP_ACTIVATE_REQ)) 1 -1" (1 "011")
ANNOTATION: "Called only from the MSG_MISC arm of the length decode: the message type is always Misc"
Condition 2 "316560448" "(g[7:4] == packet_def_pkg::MSG_MISC) 1 -1" (1 "0")
ANNOTATION: "Lane 1 holds an Activation message only when it is valid: only a CrdtGrant in the last granule is held back"
Condition 39 "2822065051" "(w_misc_lane_valid[1] & (w_misc_activation_packet.misc_op == MISC_OP_ACTIVATION)) 1 -1" (1 "01")
CHECKSUM: "2702887194 2106901319"
ANNOTATION: "ModuleName: AOU_RX_CORE"
MODULE: AOU_RX_CORE
ANNOTATION: "Called only from the MSG_MISC arm of the length decode: the message type is always Misc"
Condition 1 "3002353940" "((g[7:4] == packet_def_pkg::MSG_MISC) & (g[3:1] == MISC_OP_ACTIVATION) & ({g[0], g[15:13]} == packet_def_pkg::ACTOP_ACTIVATE_REQ)) 1 -1" (1 "011")
ANNOTATION: "Called only from the MSG_MISC arm of the length decode: the message type is always Misc"
Condition 2 "316560448" "(g[7:4] == packet_def_pkg::MSG_MISC) 1 -1" (1 "0")
ANNOTATION: "Lane 1 holds an Activation message only when it is valid: only a CrdtGrant in the last granule is held back"
Condition 39 "2822065051" "(w_misc_lane_valid[1] & (w_misc_activation_packet.misc_op == MISC_OP_ACTIVATION)) 1 -1" (1 "01")
//
// AOU_TX_AXI_BUFFER: the ReadData message builder of the extra R lanes (TX_R_LANES > 1). Its
// RDLEN is the one the RP's 3-to-1 AXI mux (AOU_AXI4MUX_3X1_TOP) drives with each ReadData beat:
// 00, 01 or 10 only. One block per checksum, as the lane count differs by build, and the line
// checksum also by whether the choice of the lanes looks up how their ReadData fit (widest FDI
// 128 bytes).
CHECKSUM: "2395283888 1430139682"
ANNOTATION: "ModuleName: AOU_TX_AXI_BUFFER"
MODULE: AOU_TX_AXI_BUFFER
ANNOTATION: "Dead default: RDLEN comes from the RP's 3-to-1 mux, which drives only 256, 512 or 1024 bits (00, 01, 10)"
Block 91 "857683678" "raw = '0;"
CHECKSUM: "2395283888 3420627143"
ANNOTATION: "ModuleName: AOU_TX_AXI_BUFFER"
MODULE: AOU_TX_AXI_BUFFER
ANNOTATION: "Dead default: RDLEN comes from the RP's 3-to-1 mux, which drives only 256, 512 or 1024 bits (00, 01, 10)"
Block 91 "857683678" "raw = '0;"
CHECKSUM: "2395283888 3983033019"
ANNOTATION: "ModuleName: AOU_TX_AXI_BUFFER"
MODULE: AOU_TX_AXI_BUFFER
ANNOTATION: "Dead default: RDLEN comes from the RP's 3-to-1 mux, which drives only 256, 512 or 1024 bits (00, 01, 10)"
Block 81 "857683678" "raw = '0;"
CHECKSUM: "2395283888 458996217"
ANNOTATION: "ModuleName: AOU_TX_AXI_BUFFER"
MODULE: AOU_TX_AXI_BUFFER
ANNOTATION: "Dead default: RDLEN comes from the RP's 3-to-1 mux, which drives only 256, 512 or 1024 bits (00, 01, 10)"
Block 81 "857683678" "raw = '0;"
CHECKSUM: "2395283888 351796635"
ANNOTATION: "ModuleName: AOU_TX_AXI_BUFFER"
MODULE: AOU_TX_AXI_BUFFER
ANNOTATION: "Dead default: RDLEN comes from the RP's 3-to-1 mux, which drives only 256, 512 or 1024 bits (00, 01, 10)"
Branch 10 "450750142" "rdlen" (3) "rdlen default"
CHECKSUM: "2395283888 1059772248"
ANNOTATION: "ModuleName: AOU_TX_AXI_BUFFER"
MODULE: AOU_TX_AXI_BUFFER
ANNOTATION: "Dead default: RDLEN comes from the RP's 3-to-1 mux, which drives only 256, 512 or 1024 bits (00, 01, 10)"
Branch 12 "450750142" "rdlen" (3) "rdlen default"
//
// AOU_TX_QOS_ARBITER: the arm for no last grant, for 1 RP and for 2 to 4 RPs. The grant register
// resets one-hot and loads only when a request is present and the arbiter is enabled. What it
// loads is then one-hot: the arbiter's own grant, or the RP of the last request sent in that
// cycle (I_LANE_GRANT). In the QoS modes every request carries a non-zero priority. With one RP
// the grant is a constant 1. The matching condition row stays uncovered: its number differs
// between the variants, and in a merge of several configurations an item for it from a build with
// 2 to 4 RPs excludes a row of another condition instead, with the wrong reason.
CHECKSUM: "1758539347 2775478574"
ANNOTATION: "ModuleName: AOU_TX_QOS_ARBITER"
MODULE: AOU_TX_QOS_ARBITER
ANNOTATION: "Dead arm: the last grant is one-hot from reset and only loads a one-hot grant"
Branch 0 "1076042562" "(|r_grant)" (1) "(|r_grant) 0"
CHECKSUM: "1758539347 2809212957"
ANNOTATION: "ModuleName: AOU_TX_QOS_ARBITER"
MODULE: AOU_TX_QOS_ARBITER
ANNOTATION: "Dead arm: the last grant is one-hot from reset and only loads a one-hot grant"
Branch 0 "1076042562" "(|r_grant)" (1) "(|r_grant) 0"
//
// AOU_WRITE_TRANS_WDT: the timer's casez on {clear, increment} covers 1?, 01 and 00, every value.
CHECKSUM: "2555470165 4112139111"
ANNOTATION: "ModuleName: AOU_WRITE_TRANS_WDT"
MODULE: AOU_WRITE_TRANS_WDT
ANNOTATION: "Dead default: the three arms cover every value of the 2-bit {clear, increment} selector"
Block 7 "594931631" "r_tmr_cnt <= 'x;"
CHECKSUM: "2555470165 2130799301"
ANNOTATION: "ModuleName: AOU_WRITE_TRANS_WDT"
MODULE: AOU_WRITE_TRANS_WDT
ANNOTATION: "Dead default: the three arms cover every value of the 2-bit {clear, increment} selector"
Branch 0 "1920796487" "(!I_RESETN_ACLK)" (4) "(!I_RESETN_ACLK) 0,default"
//
// ASYNC_APB_BRIDGE_SI: the APB bridge's subordinate-side FSM has four states in a 2-bit register,
// each with its own arm. (The manager-side FSM's default is hit at time zero, before reset, so it
// is not excluded.)
CHECKSUM: "1960868684 426701055"
ANNOTATION: "ModuleName: ASYNC_APB_BRIDGE_SI"
MODULE: ASYNC_APB_BRIDGE_SI
ANNOTATION: "Dead default: the four arms cover every value of the 2-bit state register"
Block 17 "1804852461" "si_nxt_st = ST_S_IDLE;"
CHECKSUM: "1960868684 2478846714"
ANNOTATION: "ModuleName: ASYNC_APB_BRIDGE_SI"
MODULE: ASYNC_APB_BRIDGE_SI
ANNOTATION: "Dead default: the four arms cover every value of the 2-bit state register"
Branch 1 "849670951" "r_si_crt_st" (8) "r_si_crt_st default,-,-,-,-"
