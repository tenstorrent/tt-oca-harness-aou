// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
//
// L2: FDI link state. The Adapter-side link-state agent (pl_state_sts per
// FDI, inband_pres, wake/clk/rx_active handshakes, Adapter-initiated events)
// and its monitor with the handshake checks (UCIe r3.0 §10.2, §10.3).

package ucie_lsm_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"
  `include "ucie_fdi_macros.svh"
  import ucie_fdi_pkg::*;

  // Adapter link states (pl_state_sts)
  typedef enum bit [3:0] {
    LSM_RESET,
    LSM_ACTIVE,
    LSM_ACTIVE_PMNAK,
    LSM_L1,
    LSM_L2,
    LSM_LINKRESET,
    LSM_LINKERROR,
    LSM_RETRAIN,
    LSM_DISABLED,
    LSM_UNKNOWN
  } ucie_lsm_state_e;

  // Protocol Layer requests (lp_state_req)
  typedef enum bit [3:0] {
    LSM_REQ_NOP,
    LSM_REQ_ACTIVE,
    LSM_REQ_L1,
    LSM_REQ_L2,
    LSM_REQ_LINKRESET,
    LSM_REQ_RETRAIN,
    LSM_REQ_DISABLED,
    LSM_REQ_RESERVED
  } ucie_lsm_req_e;

  typedef enum bit [3:0] {
    LSM_EV_BRINGUP,      // Reset to Active (clk_req, inband_pres, Active entry)
    LSM_EV_RETRAIN,      // Active to Retrain and back
    LSM_EV_LINKERROR,    // Active to LinkError, then Reset and bringup
    LSM_EV_L1_ENTRY,     // stallreq/ack, Active to L1, unasked (cfg.pm_by_adapter)
    LSM_EV_L1_EXIT,      // the remote die leaves PM: clk_req wake, L1 or L2 back to Active
    LSM_EV_LINK_RESET,   // Active to LinkReset, then Reset and bringup
    LSM_EV_INBAND_DROP,  // inband_pres low for a while in Reset
    LSM_EV_CLK_WAKE,     // a pl_clk_req handshake
    LSM_EV_IDLE,         // wait `cycles`
    LSM_EV_DISABLED,     // Active to Disabled, then Reset and bringup
    LSM_EV_ABORT,        // a bringup or an L1 exit abandoned part-way (ucie_lsm_item::at)
    LSM_EV_RX_PAUSE      // the rx_active handshake down and up again, the status Active throughout
  } ucie_lsm_ev_e;

  // Where LSM_EV_ABORT leaves the bringup or the L1 exit (ucie_lsm_driver::do_abort)
  typedef enum bit [1:0] {
    LSM_AB_RESET,        // Reset before pl_inband_pres: training never completed
    LSM_AB_WAKE,         // `gap` cycles after the pl_clk_req that wakes the Protocol Layer
                         // (0: status first)
    LSM_AB_REQ_ACTIVE    // `gap` cycles after the Protocol Layer requested Active, before the
                         // Active entry
  } ucie_lsm_abort_e;

  // When the Adapter trains the link again after a link-down (LinkError,
  // LinkReset or Disabled -> Reset; UCIe r3.0 §10.3.3.8, ucie_lsm_cfg::restart_on).
  typedef enum bit [1:0] {
    LSM_RESTART_SW,      // the Adapter's own decision (software, say), sw_restart_delay later
    LSM_RESTART_PL,      // the Protocol Layer's NOP->Active on lp_state_req in Reset
    LSM_RESTART_EITHER   // whichever comes first
  } ucie_lsm_restart_e;

  // What takes the link out of LinkReset, Disabled or LinkError to Reset
  // (UCIe r3.0 §10.3.3.5 rule 1, §10.3.3.6, §10.3.3.7; ucie_lsm_cfg::down_exit_on).
  typedef enum bit [1:0] {
    LSM_EXIT_INTERNAL,   // the Adapter's internal request, after the dwell
    LSM_EXIT_PL,         // the Protocol Layer's Active request on lp_state_req
    LSM_EXIT_EITHER      // whichever comes first
  } ucie_lsm_exit_e;

  // UCIe state codes on pl_state_sts and lp_state_req (r3.0 Table 10-3).
  // States without a code return 4'hF with ok=0.
  function automatic logic [3:0] sts_code(ucie_lsm_state_e s, output bit ok);
    ok = 1'b1;
    case (s)
      LSM_RESET:        return 4'h0;
      LSM_ACTIVE:       return 4'h1;
      LSM_ACTIVE_PMNAK: return 4'h3;
      LSM_L1:           return 4'h4;
      LSM_L2:           return 4'h8;
      LSM_LINKRESET:    return 4'h9;
      LSM_LINKERROR:    return 4'hA;
      LSM_RETRAIN:      return 4'hB;
      LSM_DISABLED:     return 4'hC;
      default: begin ok = 1'b0; return 4'hF; end
    endcase
  endfunction

  function automatic ucie_lsm_state_e sts_decode(logic [3:0] code);
    case (code)
      4'h0:    return LSM_RESET;
      4'h1:    return LSM_ACTIVE;
      4'h3:    return LSM_ACTIVE_PMNAK;
      4'h4:    return LSM_L1;
      4'h8:    return LSM_L2;
      4'h9:    return LSM_LINKRESET;
      4'hA:    return LSM_LINKERROR;
      4'hB:    return LSM_RETRAIN;
      4'hC:    return LSM_DISABLED;
      default: return LSM_UNKNOWN;
    endcase
  endfunction

  function automatic logic [3:0] req_code(ucie_lsm_req_e r);
    case (r)
      LSM_REQ_NOP:       return 4'h0;
      LSM_REQ_ACTIVE:    return 4'h1;
      LSM_REQ_L1:        return 4'h4;
      LSM_REQ_L2:        return 4'h8;
      LSM_REQ_LINKRESET: return 4'h9;
      LSM_REQ_RETRAIN:   return 4'hB;
      LSM_REQ_DISABLED:  return 4'hC;
      default:           return 4'hF;
    endcase
  endfunction

  function automatic ucie_lsm_req_e req_decode(logic [3:0] code);
    case (code)
      4'h0:    return LSM_REQ_NOP;
      4'h1:    return LSM_REQ_ACTIVE;
      4'h4:    return LSM_REQ_L1;
      4'h8:    return LSM_REQ_L2;
      4'h9:    return LSM_REQ_LINKRESET;
      4'hB:    return LSM_REQ_RETRAIN;
      4'hC:    return LSM_REQ_DISABLED;
      default: return LSM_REQ_RESERVED;
    endcase
  endfunction

  // States in which the Adapter and the Protocol Layer may gate their clocks
  // (UCIe r3.0 §10.2.3): Reset, LinkReset, Disabled and the PM states. Leaving
  // one, and moving a level signal in one, takes the pl_clk_req handshake
  // (§10.2.3.2 rules 5 to 7).
  function automatic bit lsm_gated(ucie_lsm_state_e s);
    return s inside {LSM_RESET, LSM_LINKRESET, LSM_DISABLED, LSM_L1, LSM_L2};
  endfunction

  // The legal status changes (UCIe r3.0 Table 10-4 and §10.3.3): whether `to`
  // may follow `from` directly. Active.PMNAK is a sub-state of Active, entered
  // and left for PM only through it (§10.2.9). LSM_UNKNOWN: a reserved code,
  // which may never be entered.
  function automatic bit lsm_next_ok(ucie_lsm_state_e from, ucie_lsm_state_e to);
    // LinkError from every state, Disabled from every state but LinkError,
    // LinkReset from every state but those two.
    if (to == LSM_LINKERROR) return 1'b1;
    if (to == LSM_DISABLED) return from != LSM_LINKERROR;
    if (to == LSM_LINKRESET) return !(from inside {LSM_LINKERROR, LSM_DISABLED});
    case (from)
      LSM_RESET:        return to == LSM_ACTIVE;
      LSM_ACTIVE:       return to inside {LSM_ACTIVE_PMNAK, LSM_L1, LSM_L2, LSM_RETRAIN};
      LSM_ACTIVE_PMNAK: return to inside {LSM_ACTIVE, LSM_RETRAIN};
      LSM_L1:           return to == LSM_RETRAIN;
      LSM_RETRAIN:      return to == LSM_ACTIVE;
      default:          return to == LSM_RESET;  // L2, LinkReset, Disabled, LinkError
    endcase
  endfunction

  `include "l2/ucie_lsm_cfg.svh"
  `include "l2/ucie_lsm_obs.svh"
  `include "l2/ucie_lsm_observer.svh"
  `include "l2/ucie_lsm_item.svh"
  `include "l2/ucie_lsm_fcov.svh"
  `include "l2/ucie_lsm_monitor.svh"
  `include "l2/ucie_lsm_driver.svh"
  `include "l2/ucie_lsm_agent.svh"
  `include "l2/ucie_lsm_event_seq.svh"
  `include "l2/ucie_lsm_l1_seq.svh"

endpackage
