// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins table of aou_qos_order_chk's covergroup (aou_fc_macros.svh): per
// checked round and message class, the arbitration mode programmed
// (PRIOR_RP_AXI.ARB_MODE, from the register mirror) together with what the
// send order on the FDI showed, counted only when the check passed. The value
// is 4 x mode + outcome, the outcome being the tier order held (0), the lowest
// tier promoted past the starvation timer (1) or round-robin alternation (2).
// A mode only has the outcomes its rounds can show: ARB_MODE 0 and the
// reserved 3 put every RP in one round-robin tier (MAS 3.2.1), so they show
// alternation only; Port QoS shows all three (equal PRIOR gives
// alternation); AXI QoS shows tier order and promotion. AXI QoS among equal
// AxQOS classes would alternate too, but no scenario runs it, so it has no bin.
`define AOU_QOS_ORDER_FC_RESULT(B) \
  `B``_BIN(rr_alternation, 2, 2) \
  `B``_BIN(port_tier_order, 4, 4) `B``_BIN(port_promoted, 5, 5) \
  `B``_BIN(port_alternation, 6, 6) \
  `B``_BIN(axi_tier_order, 8, 8) `B``_BIN(axi_promoted, 9, 9) \
  `B``_BIN(rsvd_alternation, 14, 14)
