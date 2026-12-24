// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// How the packer lays messages into flits. The default is DUT-like: messages
// in submission order, except that requests and responses go ahead of bulk
// data (bulk_last), packed back to back from the first free granule,
// spanning freely into the next flit, credits returned through the header,
// except that a few writes send WriteData ahead of their WriteReq
// (wdata_first_pct). Every other setting is still legal unless a field says
// "injection".
class aou_packer_policy extends uvm_object;
  `uvm_object_utils(aou_packer_policy)

  // Messages started per flit; 0 is no limit (1 gives minimum density).
  int unsigned      max_msgs_per_flit;
  // With max_msgs_per_flit, the same RP's WriteData placed right after a
  // WriteReq does not count: the pair shares the flit (max_msgs_per_flit 1
  // then gives one request, or one WriteReq with its first WriteData, per
  // flit). With bulk_last the pick prefers queued requests over data, so a
  // second RP's WriteReq can take the data's place; the perf windows that use
  // this (+perf_l3_one_msg=1) run one transaction at a time.
  bit               wreq_wdata_pair = 1'b0;
  // Percent chance of leaving 1..max_hole empty granules before a message.
  int unsigned      hole_pct;
  int unsigned      max_hole = 4;
  // First new message in each flit starts here when >= 0 (MsgStart anywhere).
  int               start_granule = -1;
  // A message longer than split_at starts at 48 - split_at, so exactly
  // split_at of its granules land in this flit (forced split at granule k).
  int               split_at = -1;
  bit               allow_span = 1'b1;
  // Pick randomly among the eligible queue heads instead of oldest first:
  // reorders across RPs and credit classes, never within one.
  bit               random_order;
  // Requests, write responses and Misc go ahead of queued ReadData and
  // WriteData, oldest first among themselves, as a die with a separate lane
  // per message class sends them (the DUT does). Without it every message
  // waits behind all data queued before it: a ReadReq or WriteResp queued
  // behind 32 bursts of read data waits hundreds of cycles, and the other
  // die's link idles for want of requests. 0 is the plain oldest-first order,
  // still legal. random_order ignores it.
  bit               bulk_last = 1'b1;
  // While WriteData and ReadData both wait with credit, send them in turn:
  // the pick that would fall on the kind sent last takes the oldest waiting
  // message of the other kind instead. The order inside each (RP, class)
  // queue is kept, and requests and responses still go first with bulk_last.
  // Without bulk_last (+l3_bulk_last=0) newer data can pass a request or
  // response: while data queued before it waits, data of the other kind
  // queued after it can leave first (at most one message per older data
  // message), and so a WriteData can leave before its own WriteReq. Both are
  // legal (AoU v0.8 5.7 does not order a WriteReq against its WriteData) and
  // bounded, so nothing starves.
  // A die that takes WriteData and ReadData in the same cycle shares its link
  // this way (the DUT does: MAS, TX core).
  // Without it bulk data goes oldest first, and since a write's data is
  // queued whole when the write is issued, the link carries long runs of one
  // kind: where one AXI beat per cycle per RP of one kind is less than the
  // link holds, part of each flit then stays empty. Both orders are legal:
  // which message a packer selects next is implementation defined (AoU v0.8
  // 3, "Interface Structure"). Off in a new policy object. The T1 tests draw
  // it per run from the stimulus profile (aou_t1_resp_wts_t::data_alt_pct:
  // half each way, always in turn in the perf profile), unless the test sets
  // it; +l3_data_alt=0|1 forces it. Like
  // the batched WriteResps it is the run's choice and not part of a layout,
  // so the set_*() presets leave it.
  // random_order ignores it. With wreq_wdata_pair a ReadData may take the
  // place of the WriteData that would have shared its WriteReq's flit.
  bit               data_alternate = 1'b0;
  // Send a flit that only returns credits when nothing else is ready.
  bit               credit_only_flits = 1'b1;
  // Percent chance that a flit with work pending goes out empty instead.
  int unsigned      empty_flit_pct;
  aou_cred_method_e cred_method = AOU_CRM_DUT_LIKE;
  // Non-Activation Misc messages per half-flit (v0.8 4.4 allows 2, so only
  // 1 and 2 are legal). There is no knob for the v0.7 layout (anything beside
  // an Activation message), which v0.8 forbids and whose receiver reaction it
  // does not define.
  int unsigned      misc_per_half_max = 2;
  // Percent of our Activation flits that carry what 4.4 (v0.9 draft) lets
  // share them: the initial CrdtGrant beside our ActivateAck (or beside our
  // ActivateReq when that follows our Ack and the grant is still due), and
  // the WriteResp/ReadData we still owe beside our DeactivateReq. The rest,
  // and every DeactivateAck flit, carry the Activation alone. The DUT's RX
  // has to take both layouts.
  int unsigned      act_share_pct = 50;
  // Hold every credited message back (Misc still goes) until cleared, so a
  // batch queues up and leaves in densely packed flits; the caller kicks the
  // model when it clears the hold.
  bit               hold_credited;
  // Percent chance that an AXI message to the DUT without a fixed FLEX gets
  // a random one. v0.8 makes FLEX the AXI USER[15:0] (5.2 / 11.1): the DUT
  // presents what it receives on its ports' USER outputs (aou_t1_attr_chk
  // DP-R12), so a message whose FLEX the remote AXI agent chose (flex_fixed)
  // keeps all 16 bits; only the others get FLEX[11:0] randomised here, with
  // FLEX[15:12] 0 (v0.7's PROF / PROFEXTLEN; the name predates v0.8).
  int unsigned      prof_pct;
  // A message that would not end in this flit is swapped for the largest
  // eligible queue head that does (reorders across queues only), so flits
  // fill to exactly G47.
  bit               best_fit;
  // Zero-credit CrdtGrant messages added to a flit, up to misc_per_half_max
  // per half (legal Misc no DUT sends). They go before a CrdtGrant at G47
  // (grant_span_pct), so that grant can be the second Misc of its half; they
  // leave it a Misc slot there.
  int unsigned      zero_grants;
  // Percent of flits whose CrdtGrant (when credit is due) starts at G47 and
  // ends in G0 of the next flit, after empty granules, instead of going early
  // in the flit. 4.4 lets any message continue in G0 of the next flit; no DUT
  // layout puts a Misc message there.
  int unsigned      grant_span_pct;
  // Percent of flits with credit to return whose credit goes out only in
  // CrdtGrant messages spread over both 128-byte halves: 0 to 2 in the first
  // half and 1 or 2 in the second, each but the last carrying part of what is
  // due, the last the rest (no header MsgCredit in such a flit). 4.4 allows two
  // Misc messages per half-flit, so a flit may carry four CrdtGrants with
  // credit, and a receiver must take credit from every one of them (#165: a
  // 256-byte FDI receiver once kept only the first two). -1: the env draws it
  // per seed (aou_t1_env_cfg::draw_remote()); the set_*() presets set 0.
  int               grant_spread_pct = -1;
  // Percent of WriteReqs held back until wdata_first_beats of their own
  // WriteData messages have gone first. AoU v0.8 5.7 does not order a
  // WriteReq against its WriteData, and another die may send the data first;
  // the DUT's RX has to take either order. 0 sends every WriteReq in
  // submission order. A WriteReq is held only while the RP's next WriteData
  // can go (it has WDATA credit and the link allows it), so the order never
  // waits on credit the DUT returns only once the WriteReq has arrived.
  int unsigned      wdata_first_pct = 5;
  // WriteData messages sent ahead of the held WriteReq: 0 picks 1 to the
  // whole burst per write; N sends N, or the whole burst when shorter.
  int unsigned      wdata_first_beats;
  // Stimulus: no WriteReq goes on these RPs (bit r: RP field r), as if the
  // model had no WREQ credit there, while their WriteData still goes on WDATA
  // credit. The data of several writes then waits at the receiver ahead of
  // every WriteReq, up to the WDATA credit it advertised. The caller clears
  // the mask and kicks the model to let the WriteReqs go.
  bit [AOU_RP_MAX-1:0] hold_wreq_rps;
  // Stimulus timing rather than layout, so the set_*() presets leave it: with
  // wresp_batch non-zero the env holds our WriteResps back in windows
  // (hold_wresp, aou_t1_env) until wresp_batch of them are queued or
  // wresp_batch_wait cycles have passed, as a subordinate that returns its
  // write responses in batches would. They then leave together, up to 48 in
  // one flit (a WriteResp is one granule, v0.8 4.4). The hold applies only
  // while the link is ENABLED and we have not asked to deactivate. 0 sends each
  // WriteResp as soon as it has credit.
  int unsigned      wresp_batch = 0;
  int unsigned      wresp_batch_wait = 300;
  bit               hold_wresp;

  function new(string name = "aou_packer_policy");
    super.new(name);
  endfunction

  function void set_dut_like();
    max_msgs_per_flit = 0;
    hole_pct = 0;
    start_granule = -1;
    split_at = -1;
    allow_span = 1'b1;
    random_order = 1'b0;
    bulk_last = 1'b1;
    empty_flit_pct = 0;
    cred_method = AOU_CRM_DUT_LIKE;
    hold_credited = 1'b0;
    prof_pct = 0;
    zero_grants = 0;
    grant_span_pct = 0;
    grant_spread_pct = 0;
    best_fit = 1'b0;
    wdata_first_pct = 5;
    wdata_first_beats = 0;
    hold_wreq_rps = '0;
  endfunction

  function void set_sparse();
    set_dut_like();
    hole_pct = 50;
    max_hole = 6;
    random_order = 1'b1;
    cred_method = AOU_CRM_MIXED;
  endfunction

  function void set_max_density();
    set_dut_like();
  endfunction

  function void set_min_density();
    set_dut_like();
    max_msgs_per_flit = 1;
    allow_span = 1'b0;
  endfunction

  function void set_random();
    set_dut_like();
    hole_pct = $urandom_range(0, 40);
    max_hole = $urandom_range(1, 8);
    max_msgs_per_flit = $urandom_range(0, 3) == 0 ? $urandom_range(1, 4) : 0;
    allow_span = 1'($urandom_range(0, 3) != 0);
    random_order = 1'($urandom_range(0, 1));
    bulk_last = 1'($urandom_range(0, 1));
    empty_flit_pct = $urandom_range(0, 1) * 5;
    cred_method = aou_cred_method_e'($urandom_range(0, 3));
    wdata_first_pct = $urandom_range(0, 2) * 25;
    wdata_first_beats = ($urandom_range(0, 1) == 0) ? 0 : 256;
  endfunction

  virtual function string convert2string();
    return $sformatf({"max_msgs=%0d/pair=%0d hole=%0d%%/%0d start=%0d split=%0d span=%0d rand=%0d ",
                      "cred_only=%0d empty=%0d%% cred=%0d misc_half=%0d hold=%0d ",
                      "prof=%0d%% zero_grants=%0d grant_span=%0d%% grant_spread=%0d%% ",
                      "best_fit=%0d ",
                      "wdata_first=%0d%%/%0d hold_wreq=%b bulk_last=%0d data_alt=%0d ",
                      "wresp_batch=%0d/%0d"},
                     max_msgs_per_flit, wreq_wdata_pair, hole_pct, max_hole, start_granule,
                     split_at, allow_span, random_order, credit_only_flits, empty_flit_pct,
                     cred_method, misc_per_half_max, hold_credited, prof_pct,
                     zero_grants, grant_span_pct, grant_spread_pct, best_fit, wdata_first_pct,
                     wdata_first_beats, hold_wreq_rps, bulk_last, data_alternate, wresp_batch,
                     wresp_batch_wait);
  endfunction
endclass
