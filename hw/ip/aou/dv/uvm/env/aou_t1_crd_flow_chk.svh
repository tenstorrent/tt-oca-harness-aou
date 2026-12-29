// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Credit flow on the DUT's TX side, in every test (AoU v0.7 chapter 6: credit
// is per RP and class; MAS 3.9).
//
// Per local RP x and credit class c the checker tracks whether the DUT has
// work of class c for x at its TX input, from the AXI pins:
//   WREQ   an S-port AW accepted and not yet sent as a WriteReq (matched by
//          ID), its write data accepted or presented; or an AW and W presented
//          while x has no write in flight (no outstanding limit can apply). A
//          write answered early is still in flight: with EARLY_BRESP_EN set it
//          holds an early-table entry until the remote die's actual B, and
//          with the table full the DUT takes no AW (MAS 3.7.5);
//   RREQ   an S-port AR accepted and not yet sent as a ReadReq; or an AR
//          presented while x has no read in flight;
//   WDATA  S-port W presented and not accepted, owed to a write whose
//          WriteReq has been sent: the S port takes W in AW order, so the
//          beats owed to the writes already sent come before those of any
//          later AW still waiting to be sent, which do not count;
//   RDATA  M-port R presented and not accepted; or an M-port read complete
//          (RLAST accepted, no other M-port read of that ID open) that ends
//          its remote read, whose last ReadData has not been sent;
//   WRESP  M-port B presented and not accepted; or an M-port B accepted, no
//          other M-port write of that ID open, that ends its remote write,
//          whose WriteResp has not been sent.
//          The DUT may split a remote request into several M-port bursts and
//          answers it once, after the last (MAS "Response Reassembly"), so a
//          response is owed only once every burst of its request is answered.
//          Between bursts the next one may wait for anything: AWREADY or
//          ARREADY, WriteData the remote die has not sent yet (it waits for
//          WDATA credit, which the DUT may return only with its low-power
//          heartbeat), or data held up in the DUT's receive path; no M-port
//          transaction of the ID is open then, yet nothing is due. The bursts
//          each request becomes come from aou_t1_mshape_chk, which predicts
//          them from the remote die's requests and the split registers: the
//          M-port responses of an ID recorded and not yet answered end a
//          request when there are more of them than the bursts of the request
//          in progress already completed.
// A message the DUT sends ends every pending entry of its ID. When the link
// closes the M-port queues restart, and an M-port response counts only for a
// request issued since the link last closed; S-port requests not yet sent stay
// pending, since the DUT still holds them and sends them once the link
// reopens, so a request split into several
// M-port bursts, a response the DUT drops or an orphan beat after a reset
// never counts as work.
// Write work counts only while no other RP's manager is behind with write
// data it owes, since the S ports share one AW/W path that may wait for it.
// x has credit for c when the remote die has advertised at least the largest
// message of c (L3 credit manager, on wire RP DEST_RP[x]); a write also needs
// WDATA credit. x is eligible for c when it has both work and credit, starved
// when it has messages of some class queued (an accepted or presented AW, or
// write data presented, counts without the conditions above) and no credit
// for them.
//
// While the link is open (ENABLED, no deactivation under way, lp_linkerror
// low), counted on the cycles the Adapter takes a beat (PHY Active, pl_trdy
// high) and the DUT has sent no message of another class for busy_cycles, a
// class stalls while some RP is eligible for it and the DUT sends no message
// of the class on any RP:
//   T1-C01 (independent per-RP progress): the stall reaches block_cycles
//          while another RP is starved. One RP without credit must not hold
//          back the others (tenstorrent/tt-oca-harness-aou#97). For WriteReq
//          and WriteData the RP with credit must also be next in write order
//          (as for T1-C43).
//   T1-C02 (work conservation): the stall reaches idle_cycles.
// Each is reported once per stall. The count holds while the DUT keeps all its
// credited traffic back after a reported ID mismatch, as the MAS asks until
// software clears the error (7.2.2; aou_t1_crd_block_chk, T1-E20). Ports
// merged onto one TX lane by the asymmetric RP mapping share its credit and
// serialise their writes (MAS 3.10.4): T1-C01 does not set one against
// another, nor judge a port while a port of its lane is starved. The bounds
// come from the env config (crd_block_cycles, crd_idle_cycles); report_phase
// prints the longest stall seen, the margin to tune them by.
//
// Neither notices one RP starving while the same class keeps flowing on the
// others, so each RP and class also has its own wait:
//   T1-C43 (per-RP forward progress): no RP's messages of a class starve while
//          the RP holds credit for them and is next in that class's order.
//          The wait of RP x for class c counts the cycles the Adapter takes a
//          beat on an open link (as above), no AXI port holds the DUT back,
//          and x is eligible for c and at the head of c's order:
//            WDATA  x's oldest write still owing data is the oldest such write
//                   the DUT has sent: every WriteReq the DUT sent before it, on
//                   any RP, has had all its WriteData sent. The RPs share one W
//                   path, and the oldest write on it is the one that must not
//                   starve. The DUT need not send write data strictly in that
//                   order: under Port QoS and AXI QoS it follows the granted
//                   requests, and under Round-Robin a build whose widest FDI
//                   is 64 bytes and that has a 256-bit RP beside a wider one
//                   may send a few wider beats of a younger write first (MAS
//                   3.2, 3.2.1). The wait of
//                   the oldest write keeps counting through such beats. The
//                   DUT's own WriteReq order on the wire is taken as the grant
//                   order.
//            WREQ   no write the DUT has sent, on any RP, still owes WriteData.
//                   Taken from the RTL (PR #98): the S-port aligner sends an
//                   AW together with its first W beat and normally lets open
//                   bursts go ahead of a new AW, so a WriteReq may wait for
//                   the data of every earlier write. A WriteReq the DUT sends
//                   sooner is not counted and not an error.
//            others no documented order between RPs; eligibility alone.
//          The DUT is held back when, on any RP, one of its M-port AW, W or AR
//          channels or its S-port R or B channel has VALID high and READY low.
//          Sustained backpressure is a stress case in which the DUT must stay
//          correct, not fast, so those cycles do not count. (A response whose
//          split request still waits for its next burst is not owed at all,
//          see WRESP above.) The same holds while an M-port ID mismatch is
//          reported and not cleared: the DUT then holds all credited
//          traffic on purpose (PR #26, see aou_t1_crd_block_chk). Any other
//          cycle pauses the wait; a message of class c the DUT sends on x's
//          wire RP, a reset, DISABLED or a new activation restarts it.
//          On a lane the asymmetric RP mapping merges, a port's write is not
//          next while another port of the lane has a write accepted and not
//          yet sent: the lane sends them one at a time in an order its
//          arbiter picks (MAS 3.10.4), which this checker does not judge.
//          Under Port QoS or AXI QoS (PRIOR_RP_AXI.ARB_MODE 1 or 2) the DUT
//          serves the highest tier present first on the AW and AR channels, and
//          only PRIOR_TIMER bounds how long a Normal or Low request waits
//          behind a higher tier: it is promoted to High after TIMER_THRESHOLD
//          ticks of a prescaler that ticks every TIMER_RESOLUTION + 1 cycles
//          (MAS 3.2.1, TX_CORE QoS scheme; RDL PRIOR_RP_AXI and PRIOR_TIMER).
//          So a WriteReq or ReadReq cycle of x does not count while another RP
//          y ranks strictly above x, sent a message of the class within the
//          last busy_cycles and still has an accepted, unsent request of the
//          class and is itself eligible for it (as x must be: credit and work,
//          and for a WriteReq WriteData credit too), and x's wait, timed from
//          the cycle it began, is still shorter than THRESHOLD x
//          (RESOLUTION + 1) + RESOLUTION + 1 cycles (twice that on a lane the
//          asymmetric RP mapping merges: a request there is arbitrated within
//          its merge group, with timers of its own, then between lanes; MAS,
//          "Arbitration within a merge group"). Port QoS ranks RPs by RPn_PRIOR
//          (0 counts as 1): ports of one lane by their own, lanes by the lane
//          index's. AXI QoS ranks by the tier of the AxQOS (AXI_QOS_TO_HP
//          tested first, then AXI_QOS_TO_NP): y's last request of the class
//          against x's oldest request of the class not yet sent; x's cycles
//          count while it has none accepted. y counts as High once its own
//          oldest unsent request of the class has waited y's bound since its
//          handshake: it may then have been promoted. The settings come from
//          the register mirror at each cycle, so the checker applies a
//          reprogramming at once, to a wait in progress too; the MAS does not
//          say how the DUT arbitrates requests it accepted before a
//          mission-mode write. Being passed over within a tier, by a lower tier
//          not yet past its bound, or after x's own bound, still counts.
//          A wait that reaches starve_cycles (env cfg crd_starve_cycles) is
//          reported once. The wait covers sharing the TX with the other RPs
//          and classes; the bound catches an RP that is passed over, not slow
//          service.
//
// T1-C43 pauses a WriteReq while any sent write owes data, so a write passed
// over again and again beside a stream of long bursts needs a count of its own:
//   T1-C50 (write progress): while the oldest unsent write of RP x can go, the DUT
//          sends at most 64 WriteReqs of other RPs. It can go when its first W
//          beat is accepted, its credit has reached the DUT and none of x's
//          sent writes owes data. The MAS promises progress and no share of the
//          link (3.2.1); 64 is the bench's choice. Under Round-Robin a legal
//          count stays below 40 on every build: the WriteReqs already in the TX
//          pipeline (at most 25 or so, with their data, in the flit buffer and
//          the stages beside it), those granted while x's credit crosses the RX
//          path (8), and one turn of each other lane (3). Backpressure stops the
//          sending and with it the count. Not judged: Port QoS and AXI QoS,
//          which hold a write back for as long as the timer says (FEAT-R12,
//          FEAT-R37), RPs on a merged lane and lanes that share a DEST_RP.
//
// Coverage (not while the remote die holds a class back for the end-of-test
// usable-credit step): env.cg_crd, an RP starved and an RP eligible beside a
// starved one (plan 3.15); env.cg_crd_part, an RP whose queued work of a class
// waits on partial credit, some but less than the smallest message of the class
// at any width (3, 7 and 8 granules for a request, WriteData and ReadData), so
// that no message of the class can go, and the DUT's next message of the class
// on that RP once the rest has arrived (plan 3.13; AOU-R16 in the L3 model
// judges that it never goes on less); env.cg_crd_cls, a message of one class
// sent while some RP's work of another class has waited without credit for
// block_cycles (plan 3.16; T1-C02 and T1-C43 judge that the other classes keep
// flowing).
typedef class aou_t1_crd_block_chk;
typedef class aou_t1_early_tbl_chk;
typedef class aou_t1_mshape_chk;

class aou_t1_crd_flow_chk extends uvm_component;
  `uvm_component_utils(aou_t1_crd_flow_chk)

  uvm_analysis_imp #(aou_msg, aou_t1_crd_flow_chk) rx_msg_imp;

  aou_t1_env_cfg  cfg;
  aou_l3_model    model;
  aou_core        rm;
  aou_axi_vif_t   s_vif[];
  aou_axi_vif_t   m_vif[];
  virtual ucie_fdi_mb_if #(.DATA_W(BUS_W)) mb_vif[AOU_T1_N_PHY];
  virtual ucie_fdi_lsm_if lsm_vif;
  aou_t1_crd_block_chk blk;   // the ID-mismatch hold; null: none
  aou_t1_early_tbl_chk early; // early-table occupancy; null: none
  aou_t1_rp_map_chk rp_map;   // wire RP and own ID of each port's messages; null: identity
  aou_t1_mshape_chk mshape;   // M-port bursts of each remote request; null: one each
  bit             enable = 1'b1;
  int unsigned    block_cycles = 256;
  int unsigned    idle_cycles = 4096;
  int unsigned    starve_cycles = 500;
  // Two flits on the narrowest (32-byte) FDI path.
  int unsigned    busy_cycles = 16;
  // WriteReqs of other RPs a write that can go may see sent first (T1-C50).
  localparam int unsigned PASS_BOUND = 64;
  ucie_fdi_monitor fdi_mon;   // active PHY: flits delivered to the DUT

  // Sampled values of cg_crd, cg_crd_part and cg_crd_cls.
  int unsigned s_cls, s_ev, s_held;

  covergroup cg_crd;
    cp_cls: coverpoint s_cls {
      `AOU_T1_CRD_FC_CLS(AOU_FC_CG)
    }
    cp_ev: coverpoint s_ev {
      `AOU_T1_CRD_FC_EV(AOU_FC_CG)
    }
    x_cls_ev: cross cp_cls, cp_ev;
  endgroup
  aou_fc_group fc_crd;

  covergroup cg_crd_part;
    cp_cls: coverpoint s_cls {
      `AOU_T1_CRD_FC_PART_CLS(AOU_FC_CG)
    }
    cp_ev: coverpoint s_ev {
      `AOU_T1_CRD_FC_PART(AOU_FC_CG)
    }
    x_cls_ev: cross cp_cls, cp_ev;
  endgroup
  aou_fc_group fc_crd_part;

  covergroup cg_crd_cls;
    cp_flow: coverpoint s_cls {
      `AOU_T1_CRD_FC_CLS(AOU_FC_CG)
    }
    cp_held: coverpoint s_held {
      `AOU_T1_CRD_FC_CLS(AOU_FC_CG)
    }
    x_flow_held: cross cp_flow, cp_held;
  endgroup
  aou_fc_group fc_crd_cls;

  int unsigned longest[AOU_CC_NUM];
  int unsigned n_c01;
  int unsigned n_c02;
  int unsigned n_c43;
  // Longest per-RP wait per class (T1-C43) and the local RP that had it.
  int unsigned longest_rp_wait[AOU_CC_NUM];
  int unsigned longest_rp[AOU_CC_NUM];
  time         longest_at[AOU_CC_NUM];

  // S-port requests accepted and not yet sent, then sent and not yet answered.
  protected bit [9:0]    aw_pend[AOU_RP_MAX][$];
  protected bit [9:0]    ar_pend[AOU_RP_MAX][$];
  protected bit [9:0]    aw_sent[AOU_RP_MAX][$];
  protected bit [9:0]    ar_sent[AOU_RP_MAX][$];
  // M-port responses accepted and not yet sent as WriteResp / last ReadData,
  // how many of each ID, and M-port writes and reads open per ID.
  protected bit [9:0]    b_pend[AOU_RP_MAX][$];
  protected bit [9:0]    r_pend[AOU_RP_MAX][$];
  protected int unsigned b_n[AOU_RP_MAX][1024];
  protected int unsigned r_n[AOU_RP_MAX][1024];
  protected int unsigned m_wr_out[AOU_RP_MAX][1024];
  protected int unsigned m_rd_out[AOU_RP_MAX][1024];
  protected int unsigned wr_fly[AOU_RP_MAX];
  protected int unsigned rd_fly[AOU_RP_MAX];
  protected int unsigned w_need[AOU_RP_MAX];
  protected int unsigned w_got[AOU_RP_MAX];
  // Beats of each AW in aw_pend, and their sum: w_need less pend_beats is the
  // data of the accepted writes no longer waiting to be sent (sent, or
  // forgotten at a reset).
  protected int unsigned aw_pend_beats[AOU_RP_MAX][$];
  // Each AW in aw_pend already answered on the S port: with EARLY_BRESP_EN
  // the B may come before the write is sent (MAS 3.7). The write stays
  // pending until its WriteReq goes out, which then has no B left to wait for.
  // Whether its B may be an early one is decided by the setting when its AW
  // was accepted (aw_pend_at; aw_pend_attr {AWLOCK, AWCACHE[0]}), not by the
  // mirror at the B (aou_early_bresp_chk::may_be_early()).
  protected bit          aw_pend_early[AOU_RP_MAX][$];
  protected time         aw_pend_at[AOU_RP_MAX][$];
  protected bit [1:0]    aw_pend_attr[AOU_RP_MAX][$];
  protected int unsigned pend_beats[AOU_RP_MAX];
  protected bit          sent[AOU_CC_NUM];
  protected longint unsigned cyc;
  protected longint unsigned last_msg[AOU_CC_NUM];
  protected int unsigned stall[AOU_CC_NUM];
  protected bit          rep[AOU_CC_NUM];
  protected bit          was_starved[AOU_RP_MAX][AOU_CC_NUM];
  protected bit          was_beside[AOU_RP_MAX][AOU_CC_NUM];
  // Coverage of partial credit and of class independence: x's work of c waits
  // on partial credit now (was_partial) or did since x's last message of c
  // (part_wait), and the remote model's RX flit count when that wait was
  // first seen (part_flit); the cycles counted that x's work of c has waited
  // without credit; a class pair already sampled in the held class's current
  // wait.
  protected bit          was_partial[AOU_RP_MAX][AOU_CC_NUM];
  protected bit          part_wait[AOU_RP_MAX][AOU_CC_NUM];
  protected int unsigned part_flit[AOU_RP_MAX][AOU_CC_NUM];
  protected int unsigned st_cyc[AOU_RP_MAX][AOU_CC_NUM];
  protected bit          cls_seen[AOU_CC_NUM][AOU_CC_NUM];
  // T1-C43: each RP's wait per class and whether it was reported.
  protected int unsigned rp_wait[AOU_RP_MAX][AOU_CC_NUM];
  protected bit          rp_rep[AOU_RP_MAX][AOU_CC_NUM];
  // T1-C43 under QoS: the cycle each RP last sent a message of each class and
  // the AxQOS of its last request of each class, the cycle its current wait
  // for a class began (0: none), the AxQOS and acceptance cycle of each
  // request in aw_pend and ar_pend, and the cycles not counted because a
  // higher tier was legally served first (see the header).
  protected longint unsigned rp_last_msg[AOU_RP_MAX][AOU_CC_NUM];
  protected bit [3:0]        rp_last_qos[AOU_RP_MAX][AOU_CC_NUM];
  protected longint unsigned wait_t0[AOU_RP_MAX][AOU_CC_NUM];
  protected bit [3:0]        aw_pend_qos[AOU_RP_MAX][$];
  protected bit [3:0]        ar_pend_qos[AOU_RP_MAX][$];
  protected longint unsigned aw_pend_t[AOU_RP_MAX][$];
  protected longint unsigned ar_pend_t[AOU_RP_MAX][$];
  int unsigned           n_qos_skip;
  // The writes the DUT has sent whose WriteData is still owed, in the order
  // of their WriteReqs on the wire: wire RP and beats owed. Bounded by the
  // writes the DUT has outstanding.
  protected int unsigned w_ord_rp[$];
  protected int unsigned w_ord_owed[$];
  protected int unsigned epoch;
  // T1-C50: x's oldest unsent write can go, and the WriteReqs of other RPs sent
  // since; whether x holds credit for a write, and the count of delivered flits
  // that shows the DUT has it.
  protected bit          wr_ready[AOU_RP_MAX];
  protected int unsigned passed[AOU_RP_MAX];
  protected bit          wr_cred[AOU_RP_MAX];
  protected int unsigned wr_cred_dlv[AOU_RP_MAX];
  int unsigned           n_c50, max_passed;

  function new(string name, uvm_component parent);
    aou_fc_db db;
    aou_fc_point p;
    bit fresh;
    super.new(name, parent);
    rx_msg_imp = new("rx_msg_imp", this);
    cg_crd = new();
    cg_crd_part = new();
    cg_crd_cls = new();
    db = aou_fc_db::get();
    fc_crd = db.group("env.cg_crd", fresh);
    if (fresh) begin
      p = fc_crd.cp("cp_cls"); `AOU_T1_CRD_FC_CLS(AOU_FC_REG)
      p = fc_crd.cp("cp_ev"); `AOU_T1_CRD_FC_EV(AOU_FC_REG)
      void'(fc_crd.add_cross("x_cls_ev", "cp_cls cp_ev"));
      fc_crd.plan("3.15");
      // Merged 12.14: one RP's class flows while another RP is starved.
      fc_crd.plan("3.15 12.14", "cp_ev", "eligible_beside_starved");
      fc_crd.plan("3.15 12.14", "x_cls_ev", "*,eligible_beside_starved");
    end
    fc_crd_part = db.group("env.cg_crd_part", fresh);
    if (fresh) begin
      p = fc_crd_part.cp("cp_cls"); `AOU_T1_CRD_FC_PART_CLS(AOU_FC_REG)
      p = fc_crd_part.cp("cp_ev"); `AOU_T1_CRD_FC_PART(AOU_FC_REG)
      void'(fc_crd_part.add_cross("x_cls_ev", "cp_cls cp_ev"));
      fc_crd_part.plan("3.13");
    end
    fc_crd_cls = db.group("env.cg_crd_cls", fresh);
    if (fresh) begin
      p = fc_crd_cls.cp("cp_flow"); `AOU_T1_CRD_FC_CLS(AOU_FC_REG)
      p = fc_crd_cls.cp("cp_held"); `AOU_T1_CRD_FC_CLS(AOU_FC_REG)
      p = fc_crd_cls.add_cross("x_flow_held", "cp_flow cp_held"); `AOU_T1_CRD_FC_X_CLS(AOU_FC_REG)
      fc_crd_cls.plan("3.16");
    end
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    block_cycles = cfg.crd_block_cycles;
    idle_cycles = cfg.crd_idle_cycles;
    void'($value$plusargs("crd_block_cycles=%d", block_cycles));
    void'($value$plusargs("crd_idle_cycles=%d", idle_cycles));
    starve_cycles = cfg.crd_starve_cycles;
    void'($value$plusargs("crd_starve_cycles=%d", starve_cycles));
  endfunction

  // The wire RP local RP x's messages of class c carry: the requests of its S
  // port go on its TX lane's DEST_RP, the responses of its M port on its own
  // (asymmetric RP mapping, MAS 3.10; aou_t1_rp_map_chk).
  function int unsigned wire_of(int unsigned x, aou_cred_class_e c);
    if (rp_map == null) return x;
    return (c inside {AOU_CC_WREQ, AOU_CC_RREQ, AOU_CC_WDATA}) ? rp_map.req_wire(x) :
                                                                  rp_map.rsp_wire(x);
  endfunction

  // Granules of the largest message of class c the DUT can send for x.
  function int unsigned need(int unsigned x, aou_cred_class_e c);
    int unsigned rb = 32;
    case (c)
      AOU_CC_WREQ, AOU_CC_RREQ: return 3;
      AOU_CC_WRESP: return 1;
      AOU_CC_WDATA: return cfg.rp_bytes[x] <= 32 ? 8 : cfg.rp_bytes[x] <= 64 ? 15 : 30;
      default: begin
        for (int unsigned r = 0; r < cfg.n_rp; r++)
          if (cfg.remote_bytes_of(r) > rb) rb = cfg.remote_bytes_of(r);
        return rb <= 32 ? 8 : rb <= 64 ? 14 : 27;
      end
    endcase
  endfunction

  // Granules of the smallest message of class c at any width: WriteDataFull
  // and ReadData at 256 bits (Tables 4-12). With less credit than this the DUT
  // can send no message of c at all, whatever it has queued; and work offered
  // in messages of this size covers the credit whatever size the DUT's
  // messages take (aou_crd_usable_vseq).
  static function int unsigned min_msg(aou_cred_class_e c);
    case (c)
      AOU_CC_WREQ, AOU_CC_RREQ: return 3;
      AOU_CC_WDATA: return 7;
      AOU_CC_RDATA: return 8;
      default: return 1;
    endcase
  endfunction

  // Granules of class c the remote die has advertised on x's wire RP.
  function int unsigned cred_held(int unsigned x, int c);
    return model.crd.rx_outstanding[wire_of(x, aou_cred_class_e'(c))][c];
  endfunction

  function bit cred(int unsigned x, aou_cred_class_e c);
    return cred_held(x, c) >= need(x, c);
  endfunction

  function bit work(int unsigned x, aou_cred_class_e c);
    case (c)
      AOU_CC_WREQ:
        return others_w_ok(x) &&
               ((aw_pend[x].size() != 0 &&
                 (w_got[x] >= w_need[x] || s_vif[x].mon_cb.wvalid === 1'b1)) ||
                (s_vif[x].mon_cb.awvalid === 1'b1 && s_vif[x].mon_cb.awready !== 1'b1 &&
                 s_vif[x].mon_cb.wvalid === 1'b1 && wr_fly[x] == 0 &&
                 (early == null || early.held(x) == 0)));
      AOU_CC_RREQ:
        return ar_pend[x].size() != 0 ||
               (s_vif[x].mon_cb.arvalid === 1'b1 && s_vif[x].mon_cb.arready !== 1'b1 &&
                rd_fly[x] == 0);
      // The presented beat belongs to a write already sent while the beats
      // of the sent writes are not all taken; a later AW waiting to be sent
      // (it leaves with its first beat, see the header) does not stop them.
      AOU_CC_WDATA:
        return s_vif[x].mon_cb.wvalid === 1'b1 && s_vif[x].mon_cb.wready !== 1'b1 &&
               w_need[x] - pend_beats[x] > w_got[x] && others_w_ok(x);
      // A presented response counts only when it answers a request the DUT
      // issued: an orphan beat (aou_axi_sub_driver::inject_orphan, an ID no
      // M-port transaction is open for) the DUT may leave untaken for good.
      AOU_CC_RDATA:
        return (m_vif[x].mon_cb.rvalid === 1'b1 && m_vif[x].mon_cb.rready !== 1'b1 &&
                m_rd_out[x][m_vif[x].mon_cb.rid] > 0) ||
               owed(x, 1'b1);
      default:
        return (m_vif[x].mon_cb.bvalid === 1'b1 && m_vif[x].mon_cb.bready !== 1'b1 &&
                m_wr_out[x][m_vif[x].mon_cb.bid] > 0) ||
               owed(x, 1'b0);
    endcase
  endfunction

  // x has messages of class c queued, whether or not they could leave now:
  // write data presented for an accepted AW counts even before its WriteReq.
  function bit queued(int unsigned x, aou_cred_class_e c);
    if (c == AOU_CC_WDATA)
      return s_vif[x].mon_cb.wvalid === 1'b1 && s_vif[x].mon_cb.wready !== 1'b1 &&
             w_need[x] > w_got[x];
    if (c == AOU_CC_WREQ)
      return aw_pend[x].size() != 0 ||
             (s_vif[x].mon_cb.awvalid === 1'b1 && s_vif[x].mon_cb.awready !== 1'b1);
    return work(x, c);
  endfunction

  // No other RP has accepted a write whose data its manager is not presenting:
  // the S ports share one AW/W path, which may wait for a slow manager.
  function bit others_w_ok(int unsigned x);
    for (int unsigned y = 0; y < cfg.n_rp; y++)
      if (y != x && w_need[y] > w_got[y] && s_vif[y].mon_cb.wvalid !== 1'b1) return 1'b0;
    return 1'b1;
  endfunction

  // Some pending ReadData (rd) or WriteResp of x is due: no M-port
  // transaction of its ID is open any more, and its remote request has had
  // every burst answered (see the header).
  function bit owed(int unsigned x, bit rd);
    if (rd) begin
      foreach (r_pend[x][i])
        if (m_rd_out[x][r_pend[x][i]] == 0 && ends_req(x, 1'b1, r_pend[x][i])) return 1'b1;
    end else begin
      foreach (b_pend[x][i])
        if (m_wr_out[x][b_pend[x][i]] == 0 && ends_req(x, 1'b0, b_pend[x][i])) return 1'b1;
    end
    return 1'b0;
  endfunction

  // The pending M-port responses of this ID include the last burst of a remote
  // request: there are more of them than the request in progress has had.
  function bit ends_req(int unsigned x, bit rd, bit [9:0] id);
    int unsigned done = (mshape == null) ? 0 : mshape.pieces_done(x, rd, id);
    return (rd ? r_n[x][id] : b_n[x][id]) > done;
  endfunction

  // An M-port response joins x's pending ones.
  protected function void rsp_add(int unsigned x, bit rd, bit [9:0] id);
    if (rd) begin
      r_pend[x].push_back(id);
      r_n[x][id]++;
    end else begin
      b_pend[x].push_back(id);
      b_n[x][id]++;
    end
  endfunction

  // The DUT sent the WriteResp or last ReadData of this ID: all its pending
  // M-port responses are answered.
  protected function void rsp_end(int unsigned x, bit rd, bit [9:0] id);
    if (rd) begin
      drop_all(r_pend[x], id);
      r_n[x][id] = 0;
    end else begin
      drop_all(b_pend[x], id);
      b_n[x][id] = 0;
    end
  endfunction

  protected function void rsp_clear(int unsigned x);
    foreach (b_pend[x][i]) b_n[x][b_pend[x][i]] = 0;
    foreach (r_pend[x][i]) r_n[x][r_pend[x][i]] = 0;
    b_pend[x].delete();
    r_pend[x].delete();
  endfunction

  function bit eligible(int unsigned x, aou_cred_class_e c);
    if (!work(x, c) || !cred(x, c)) return 1'b0;
    return c != AOU_CC_WREQ || cred(x, AOU_CC_WDATA);
  endfunction

  // x is next in c's order (T1-C43). Write data: x's oldest write still owing
  // data is the oldest the DUT has sent. A WriteReq: no write the DUT has sent
  // still owes data (from the RTL's aligner, see the header).
  // On a lane the asymmetric RP mapping merges, the ports' writes go one at a
  // time in an order the lane's arbiter picks (MAS 3.10.4), so a port is next
  // only while no other port of its lane has a write accepted and unsent.
  function bit at_head(int unsigned x, aou_cred_class_e c);
    if (c inside {AOU_CC_WREQ, AOU_CC_WDATA})
      for (int unsigned y = 0; y < cfg.n_rp; y++)
        if (y != x && same_lane(x, y) && (aw_pend[y].size() != 0 || w_need[y] > w_got[y]))
          return 1'b0;
    if (c == AOU_CC_WREQ) return w_ord_rp.size() == 0;
    if (c != AOU_CC_WDATA) return 1'b1;
    return w_ord_rp.size() != 0 && w_ord_rp[0] == wire_of(x, c);
  endfunction

  // Some AXI port holds the DUT back on this edge: an M-port AW, W or AR, or an
  // S-port R or B, the DUT presents and the other side does not take.
  function bit held_back();
    for (int unsigned x = 0; x < cfg.n_rp; x++) begin
      if (m_vif[x].mon_cb.awvalid === 1'b1 && m_vif[x].mon_cb.awready !== 1'b1 ||
          m_vif[x].mon_cb.wvalid === 1'b1 && m_vif[x].mon_cb.wready !== 1'b1 ||
          m_vif[x].mon_cb.arvalid === 1'b1 && m_vif[x].mon_cb.arready !== 1'b1 ||
          s_vif[x].mon_cb.rvalid === 1'b1 && s_vif[x].mon_cb.rready !== 1'b1 ||
          s_vif[x].mon_cb.bvalid === 1'b1 && s_vif[x].mon_cb.bready !== 1'b1)
        return 1'b1;
    end
    return 1'b0;
  endfunction

  // x has work of some class it has no credit for; names it in why.
  function bit starved(int unsigned x, output string why);
    why = "";
    for (int c = 0; c < AOU_CC_NUM; c++) begin
      if (queued(x, aou_cred_class_e'(c)) && !cred(x, aou_cred_class_e'(c))) begin
        why = $sformatf("RP%0d has %s queued without credit (%0d of %0d granules)", x,
                        aou_cc_name(aou_cred_class_e'(c)),
                        cred_held(x, c),
                        need(x, aou_cred_class_e'(c)));
        return 1'b1;
      end
    end
    return 1'b0;
  endfunction

  function void write(aou_msg m);
    aou_msg_req   q;
    aou_msg_wresp b;
    aou_msg_rdata d;
    int           px = -1;
    bit [9:0]     id;
    aou_cred_class_e c = m.cred_class();
    if (c == AOU_CC_NONE) return;
    sent[c] = 1'b1;
    last_msg[c] = cyc;
    if (model != null) link_check();
    w_order(m);
    // A request on a merged lane carries a remapped ID: the port and its own
    // ID come from the mapping.
    if ($cast(q, m)) begin
      id = q.id;
      if (rp_map != null) rp_map.resolve(m, px, id);
    end
    if (!sender_off(m, c, q != null, px)) cover_cls(c);
    for (int unsigned x = 0; x < cfg.n_rp; x++) begin
      if (wire_of(x, c) != int'(m.rp)) continue;
      if (q != null && rp_map != null && px != int'(x)) continue;
      // Only a message that started after the wait was seen shows that the
      // rest of the credit arrived: the DUT may start one only with its full
      // credit. The tail of a message that started earlier, such as the one
      // whose credit caused the wait, leaves the wait armed.
      if (part_wait[x][c] && m.start_flit >= int'(part_flit[x][c])) begin
        if (!aou_unjudged::off(uj_path(c), x)) sample_part(c, 1);
        part_wait[x][c] = 1'b0;
      end
      rp_wait[x][c] = 0;
      rp_rep[x][c] = 1'b0;
      rp_last_msg[x][c] = cyc;
      wait_t0[x][c] = 0;
      if (q != null) rp_last_qos[x][c] = q.qos;
      if (q != null) begin
        if (c == AOU_CC_WREQ) begin
          bit answered;
          pass(x);
          if (drop_aw(x, id, answered)) begin
            if (!answered) aw_sent[x].push_back(id);
            return;
          end
        end
        if (c == AOU_CC_RREQ && drop_ar(x, id)) begin
          ar_sent[x].push_back(id);
          return;
        end
      end else if ($cast(b, m)) begin
        rsp_end(x, 1'b0, b.id);
      end else if ($cast(d, m) && d.last) begin
        rsp_end(x, 1'b1, d.id);
      end
    end
  endfunction

  // The W order: a WriteReq joins it, each WriteData pays one beat of the
  // oldest write still owing data on its RP (DP-R10 checks there is one).
  protected function void w_order(aou_msg m);
    aou_msg_req q;
    if (m.msg_type == AOU_MT_WREQ && $cast(q, m)) begin
      w_ord_rp.push_back(int'(m.rp));
      w_ord_owed.push_back(int'(q.len) + 1);
      return;
    end
    if (m.cred_class() != AOU_CC_WDATA) return;
    for (int i = 0; i < w_ord_rp.size(); i++) begin
      if (w_ord_rp[i] != int'(m.rp)) continue;
      w_ord_owed[i]--;
      if (w_ord_owed[i] == 0) begin
        w_ord_rp.delete(i);
        w_ord_owed.delete(i);
      end
      return;
    end
  endfunction

  // Every per-RP wait and the W order restart, and no RP has sent recently.
  protected function void forget_waits();
    w_ord_rp.delete();
    w_ord_owed.delete();
    foreach (rp_wait[x, c]) begin
      rp_wait[x][c] = 0;
      rp_rep[x][c] = 1'b0;
      wait_t0[x][c] = 0;
      rp_last_msg[x][c] = 0;
      rp_last_qos[x][c] = 0;
    end
    foreach (wr_ready[x]) begin
      hold_write(x);
      wr_cred[x] = 1'b0;
    end
  endfunction

  // DISABLED or a new activation ends every open write and every wait. Called
  // from both the message path and the sampling loop, whichever sees it first.
  protected function void link_check();
    if (model.lnk.epoch == epoch && model.lnk.state != AOU_LS_DISABLED) return;
    forget_waits();
    epoch = model.lnk.epoch;
  endfunction

  static function void drop_all(ref bit [9:0] ids[$], input bit [9:0] id);
    for (int i = ids.size() - 1; i >= 0; i--) if (ids[i] == id) ids.delete(i);
  endfunction

  protected function void forget_m(int unsigned x);
    foreach (m_wr_out[x][i]) begin
      m_wr_out[x][i] = 0;
      m_rd_out[x][i] = 0;
    end
  endfunction

  protected function void forget(int unsigned x);
    aw_pend[x].delete();
    aw_pend_beats[x].delete();
    aw_pend_early[x].delete();
    aw_pend_at[x].delete();
    aw_pend_attr[x].delete();
    aw_pend_qos[x].delete();
    aw_pend_t[x].delete();
    hold_write(x);
    pend_beats[x] = 0;
    ar_pend[x].delete();
    ar_pend_qos[x].delete();
    ar_pend_t[x].delete();
    aw_sent[x].delete();
    ar_sent[x].delete();
    rsp_clear(x);
  endfunction

  // Drops x's oldest AW of this ID waiting to be sent, with its beats.
  protected function bit drop_aw(int unsigned x, bit [9:0] id, output bit answered);
    answered = 1'b0;
    foreach (aw_pend[x][i]) begin
      if (aw_pend[x][i] == id) begin
        answered = aw_pend_early[x][i];
        del_aw(x, i);
        return 1'b1;
      end
    end
    return 1'b0;
  endfunction

  protected function void del_aw(int unsigned x, int unsigned i);
    pend_beats[x] -= aw_pend_beats[x][i];
    aw_pend[x].delete(i);
    aw_pend_beats[x].delete(i);
    aw_pend_early[x].delete(i);
    aw_pend_at[x].delete(i);
    aw_pend_attr[x].delete(i);
    aw_pend_qos[x].delete(i);
    aw_pend_t[x].delete(i);
  endfunction

  // Drops x's oldest AR of this ID waiting to be sent.
  protected function bit drop_ar(int unsigned x, bit [9:0] id);
    foreach (ar_pend[x][i]) begin
      if (ar_pend[x][i] == id) begin
        ar_pend[x].delete(i);
        ar_pend_qos[x].delete(i);
        ar_pend_t[x].delete(i);
        return 1'b1;
      end
    end
    return 1'b0;
  endfunction

  // An S-port B for a write of x not yet sent: it belongs to the oldest
  // write of the ID not yet answered (same-ID Bs come in order). If the DUT
  // may have answered that write early, by the setting when its AW was
  // accepted, it still holds it: the write is marked answered and stays
  // pending. Otherwise the DUT answered it itself and the write is gone.
  protected function void answer_aw(int unsigned x, bit [9:0] id);
    foreach (aw_pend[x][i])
      if (aw_pend[x][i] == id && !aw_pend_early[x][i]) begin
        if (early != null && early.may_be_early(x, aw_pend_at[x][i], aw_pend_attr[x][i][0],
                                                aw_pend_attr[x][i][1]))
          aw_pend_early[x][i] = 1'b1;
        else
          del_aw(x, i);
        return;
      end
  endfunction

  static function bit drop_id(ref bit [9:0] ids[$], input bit [9:0] id);
    foreach (ids[i]) begin
      if (ids[i] == id) begin
        ids.delete(i);
        return 1'b1;
      end
    end
    return 1'b0;
  endfunction

  // Reset contract: every transaction the AXI ports had is gone.
  function void reset_flush();
    for (int unsigned x = 0; x < AOU_RP_MAX; x++) begin
      forget(x);
      forget_m(x);
      wr_fly[x] = 0;
      rd_fly[x] = 0;
      w_need[x] = 0;
      w_got[x] = 0;
    end
    foreach (stall[c]) begin
      stall[c] = 0;
      rep[c] = 1'b0;
    end
    forget_waits();
    forget_cover();
  endfunction

  // The waits coverage follows end (a reset, a closed link, a class held).
  protected function void forget_cover();
    foreach (st_cyc[x, c]) begin
      st_cyc[x][c] = 0;
      was_partial[x][c] = 1'b0;
      part_wait[x][c] = 1'b0;
    end
    foreach (cls_seen[h, f]) cls_seen[h][f] = 1'b0;
  endfunction

  // The handshakes of local RP x on this edge.
  protected function void track(int unsigned x);
    if (s_vif[x].mon_cb.resetn !== 1'b1) begin
      forget(x);
      wr_fly[x] = 0;
      rd_fly[x] = 0;
      w_need[x] = 0;
      w_got[x] = 0;
      return;
    end
    if (s_vif[x].mon_cb.awvalid === 1'b1 && s_vif[x].mon_cb.awready === 1'b1) begin
      aw_pend[x].push_back(s_vif[x].mon_cb.awid);
      aw_pend_beats[x].push_back(int'(s_vif[x].mon_cb.awlen) + 1);
      aw_pend_early[x].push_back(1'b0);
      aw_pend_at[x].push_back($time);
      aw_pend_attr[x].push_back({s_vif[x].mon_cb.awlock, s_vif[x].mon_cb.awcache[0]});
      aw_pend_qos[x].push_back(s_vif[x].mon_cb.awqos);
      aw_pend_t[x].push_back(cyc);
      pend_beats[x] += int'(s_vif[x].mon_cb.awlen) + 1;
      wr_fly[x]++;
      w_need[x] += int'(s_vif[x].mon_cb.awlen) + 1;
    end
    if (s_vif[x].mon_cb.wvalid === 1'b1 && s_vif[x].mon_cb.wready === 1'b1) w_got[x]++;
    if (s_vif[x].mon_cb.bvalid === 1'b1 && s_vif[x].mon_cb.bready === 1'b1) begin
      if (!drop_id(aw_sent[x], s_vif[x].mon_cb.bid)) answer_aw(x, s_vif[x].mon_cb.bid);
      if (wr_fly[x] > 0) wr_fly[x]--;
    end
    if (s_vif[x].mon_cb.arvalid === 1'b1 && s_vif[x].mon_cb.arready === 1'b1) begin
      ar_pend[x].push_back(s_vif[x].mon_cb.arid);
      ar_pend_qos[x].push_back(s_vif[x].mon_cb.arqos);
      ar_pend_t[x].push_back(cyc);
      rd_fly[x]++;
    end
    if (s_vif[x].mon_cb.rvalid === 1'b1 && s_vif[x].mon_cb.rready === 1'b1 &&
        s_vif[x].mon_cb.rlast === 1'b1) begin
      if (!drop_id(ar_sent[x], s_vif[x].mon_cb.rid))
        void'(drop_ar(x, s_vif[x].mon_cb.rid));
      if (rd_fly[x] > 0) rd_fly[x]--;
    end
    track_m(x);
  endfunction

  // The M-port handshakes of local RP x on this edge.
  protected function void track_m(int unsigned x);
    if (m_vif[x].mon_cb.resetn !== 1'b1) return;
    if (m_vif[x].mon_cb.awvalid === 1'b1 && m_vif[x].mon_cb.awready === 1'b1)
      m_wr_out[x][m_vif[x].mon_cb.awid]++;
    // A response counts only for a request issued while the link was open: an
    // orphan beat left over from before a reset owes nothing.
    if (m_vif[x].mon_cb.bvalid === 1'b1 && m_vif[x].mon_cb.bready === 1'b1 &&
        m_wr_out[x][m_vif[x].mon_cb.bid] > 0) begin
      m_wr_out[x][m_vif[x].mon_cb.bid]--;
      rsp_add(x, 1'b0, m_vif[x].mon_cb.bid);
    end
    if (m_vif[x].mon_cb.arvalid === 1'b1 && m_vif[x].mon_cb.arready === 1'b1)
      m_rd_out[x][m_vif[x].mon_cb.arid]++;
    if (m_vif[x].mon_cb.rvalid === 1'b1 && m_vif[x].mon_cb.rready === 1'b1 &&
        m_vif[x].mon_cb.rlast === 1'b1 && m_rd_out[x][m_vif[x].mon_cb.rid] > 0) begin
      m_rd_out[x][m_vif[x].mon_cb.rid]--;
      rsp_add(x, 1'b1, m_vif[x].mon_cb.rid);
    end
  endfunction

  // The link lets the DUT send credited messages: ENABLED, no deactivation
  // under way, lp_linkerror low.
  protected function bit link_open();
    if (model.lnk.state != AOU_LS_ENABLED || model.lnk.dreq_sent || model.lnk.dreq_rcvd ||
        model.lnk.want_deact)
      return 1'b0;
    return lsm_vif == null || lsm_vif.mon_cb.lp_linkerror !== 1'b1;
  endfunction

  // The Adapter takes a beat on this edge: the active PHY is Active with pl_trdy high.
  protected function bit fdi_ready();
    int unsigned p = cfg.lsm_cfg.active_phy;
    if (p >= AOU_T1_N_PHY || mb_vif[p] == null) return 1'b1;
    // An acknowledged stall (lp_stallack high) keeps the DUT from sending even
    // with pl_trdy high.
    return mb_vif[p].mon_cb.pl_trdy === 1'b1 && mb_vif[p].mon_cb.lp_stallack !== 1'b1 &&
           mb_vif[p].mon_cb.pl_state_sts == ucie_fdi_pkg::FDI_STS_ACTIVE;
  endfunction

  // The DUT could send a message of class c for x on this edge: the link is
  // open, the Adapter takes a beat and the remote die has advertised credit
  // for the message. Waits on the DUT's answers count only these cycles.
  function bit can_send(int unsigned x, aou_cred_class_e c);
    return link_open() && fdi_ready() && cred(x, c);
  endfunction

  protected function void sample(int unsigned c, int unsigned ev);
    s_cls = c;
    s_ev = ev;
    cg_crd.sample();
    fc_crd.sample(int'(c), int'(ev));
  endfunction

  protected function void sample_part(int unsigned c, int unsigned ev);
    s_cls = c;
    s_ev = ev;
    cg_crd_part.sample();
    fc_crd_part.sample(int'(c), int'(ev));
  endfunction

  // The DUT's message m of class c came from a path a test has given up on
  // (aou_unjudged): any local RP that sends on its wire RP (on a merged lane,
  // the port the mapping resolved for a request, px).
  protected function bit sender_off(aou_msg m, aou_cred_class_e c, bit is_req, int px);
    for (int unsigned x = 0; x < cfg.n_rp; x++) begin
      if (wire_of(x, c) != int'(m.rp)) continue;
      if (is_req && rp_map != null && px != int'(x)) continue;
      if (aou_unjudged::off(uj_path(c), x)) return 1'b1;
    end
    return 1'b0;
  endfunction

  // The DUT sent a message of class f: once per wait, each class whose work
  // some RP has held without credit for block_cycles.
  // Neither the sender (the caller checks sender_off()) nor the held RP
  // (held_long()) may be on a path a test has given up on.
  protected function void cover_cls(aou_cred_class_e f);
    for (int h = 0; h < AOU_CC_NUM; h++) begin
      if (h == int'(f) || cls_seen[h][f] || !held_long(h)) continue;
      cls_seen[h][f] = 1'b1;
      s_cls = int'(f);
      s_held = h;
      cg_crd_cls.sample();
      fc_crd_cls.sample(int'(f), h);
    end
  endfunction

  // Some RP has had work of class c waiting without credit for at least
  // crd_block_cycles, on a path a test has not given up on.
  function bit held_long(int c);
    for (int unsigned x = 0; x < cfg.n_rp; x++)
      if (st_cyc[x][c] >= block_cycles && !aou_unjudged::off(uj_path(c), x)) return 1'b1;
    return 1'b0;
  endfunction

  // Not while the remote die holds a class back for T1-C47's end-of-test step,
  // which starves every RP on purpose: the bins show what the tests reach.
  protected function void cover_rp(int unsigned x, bit any_starved);
    if (model.crd.held_any()) return;
    for (int c = 0; c < AOU_CC_NUM; c++) begin
      bit st = queued(x, aou_cred_class_e'(c)) && !cred(x, aou_cred_class_e'(c));
      bit bs = any_starved && eligible(x, aou_cred_class_e'(c));
      int unsigned h = cred_held(x, c);
      // A path a test has given up on (aou_unjudged) feeds none of the
      // starved, beside, partial-credit and class-independence coverage.
      bit uj = aou_unjudged::off(uj_path(c), x);
      bit pt = !uj && st && h != 0 && h < min_msg(aou_cred_class_e'(c));
      if (st && !was_starved[x][c] && !uj) sample(c, 0);
      if (bs && !was_beside[x][c] && !uj) sample(c, 1);
      if (pt && !was_partial[x][c]) sample_part(c, 0);
      // The model charges a message's credit in the flit it starts in, so
      // every message started by now is in rx_flits' count.
      if (pt && !part_wait[x][c]) begin
        part_wait[x][c] = 1'b1;
        part_flit[x][c] = model.rx_flits;
      end
      was_starved[x][c] = st;
      was_beside[x][c] = bs;
      was_partial[x][c] = pt;
      st_cyc[x][c] = st && !uj ? st_cyc[x][c] + 1 : 0;
    end
  endfunction

  task run_phase(uvm_phase phase);
    bit was_open = 1'b0;
    if (!enable || s_vif.size() == 0 || model == null) return;
    forever begin
      @(s_vif[0].mon_cb);
      cyc++;
      for (int unsigned x = 0; x < cfg.n_rp; x++) track(x);
      link_check();
      if (!link_open()) begin
        // S-port requests stay pending (see the header); the M-port side
        // restarts.
        for (int unsigned x = 0; x < cfg.n_rp; x++) begin
          hold_write(x);
          rsp_clear(x);
          if (was_open) forget_m(x);
        end
        was_open = 1'b0;
        foreach (stall[c]) begin
          stall[c] = 0;
          rep[c] = 1'b0;
          sent[c] = 1'b0;
        end
        forget_cover();
        continue;
      end
      was_open = 1'b1;
      for (int unsigned x = 0; x < cfg.n_rp; x++)
        if (write_ready(x)) wr_ready[x] = 1'b1;
        else hold_write(x);
      // A cycle the Adapter holds the TX (pl_trdy low, or a stall acknowledged)
      // neither counts nor ends a stall.
      if (fdi_ready()) judge();
    end
  endtask

  protected function void judge();
    int    el[AOU_CC_NUM];
    bit    st[AOU_RP_MAX];
    string why[AOU_RP_MAX];
    bit    any_st = 1'b0;
    bit    blocked = blk != null && blk.blocked();
    bit    held = held_back() || blocked;
    for (int unsigned x = 0; x < cfg.n_rp; x++) begin
      st[x] = starved(x, why[x]);
      if (st[x]) any_st = 1'b1;
    end
    if (model.crd.held_any()) forget_cover();
    for (int unsigned x = 0; x < cfg.n_rp; x++) cover_rp(x, any_st && !st[x]);
    for (int h = 0; h < AOU_CC_NUM; h++)
      if (!held_long(h)) for (int f = 0; f < AOU_CC_NUM; f++) cls_seen[h][f] = 1'b0;
    for (int c = 0; c < AOU_CC_NUM; c++) begin
      el[c] = -1;
      // Write classes count only for an RP next in write order (as T1-C43): a
      // WriteReq or WriteData waiting for an earlier write's data is the
      // documented order (MAS 3.2.1), not a lack of independence. An RP whose
      // path for the class a test has given up on doesn't count either.
      for (int unsigned x = 0; x < cfg.n_rp && el[c] < 0; x++)
        if (eligible(x, aou_cred_class_e'(c)) && !aou_unjudged::off(uj_path(c), x) &&
            (!(c inside {AOU_CC_WREQ, AOU_CC_WDATA}) || at_head(x, aou_cred_class_e'(c))))
          el[c] = int'(x);
      if (sent[c] || el[c] < 0) begin
        stall[c] = 0;
        rep[c] = 1'b0;
      end else if (!busy_other(c) && !blocked) begin
        if (stall[c] == 0) begin
          aou_rule_log::check("T1-C02", get_type_name());
          if (any_st) aou_rule_log::check("T1-C01", get_type_name());
        end
        stall[c]++;
        if (stall[c] > longest[c]) longest[c] = stall[c];
        if (!rep[c] && stall[c] >= block_cycles) report_c01(c, el[c], st, why);
        if (!rep[c] && stall[c] >= idle_cycles) report_c02(c, el[c]);
      end
      sent[c] = 1'b0;
      if (!held) for (int unsigned x = 0; x < cfg.n_rp; x++) rp_progress(x, c);
    end
  endfunction

  // T1-C43's wait of RP x for class c so far: the cycles counted since the
  // DUT last sent a message of the class on x's wire RP (aou_crd_usable_vseq
  // judges a held class on it, T1-C47).
  function int unsigned rp_wait_of(int unsigned x, aou_cred_class_e c);
    return rp_wait[x][c];
  endfunction

  // One counted cycle of RP x and class c (T1-C43).
  protected function void rp_progress(int unsigned x, int c);
    string cn;
    if (!eligible(x, aou_cred_class_e'(c)) || !at_head(x, aou_cred_class_e'(c))) return;
    if (wait_t0[x][c] == 0) wait_t0[x][c] = cyc;
    if (qos_outranked(x, c)) begin
      n_qos_skip++;
      return;
    end
    if (rp_wait[x][c] == 0) aou_rule_log::check("T1-C43", get_type_name());
    rp_wait[x][c]++;
    if (rp_wait[x][c] > longest_rp_wait[c]) begin
      longest_rp_wait[c] = rp_wait[x][c];
      longest_rp[c] = x;
      longest_at[c] = $time;
    end
    if (rp_rep[x][c] || rp_wait[x][c] < starve_cycles) return;
    cn = aou_cc_name(aou_cred_class_e'(c));
    rp_rep[x][c] = 1'b1;
    if (!aou_unjudged::off(uj_path(c), x)) n_c43++;
    `AOU_UJ_RULE_ERROR("T1-C43", uj_path(c), x, $sformatf(
        {"T1-C43: RP%0d has credit (%0d granules) and a queued %s%s, but the DUT sent no %s ",
         "on it for %0d such cycles"}, x, cred_held(x, c), cn,
        c == AOU_CC_WDATA ? " and is next in write order" : "", cn, rp_wait[x][c]))
  endfunction

  // RP x's request of class c is legally outranked this cycle under Port QoS
  // or AXI QoS, before its promotion (T1-C43; see the header): another RP y
  // that sent the class within busy_cycles, still has an unsent request of
  // it and is eligible for it, ranks strictly above x. y counts as High once
  // its oldest unsent request has waited the promotion bound.
  protected function bit qos_outranked(int unsigned x, int c);
    uvm_reg_data_t mode;
    int unsigned   tx, ty;
    if (rm == null || !(c inside {AOU_CC_WREQ, AOU_CC_RREQ})) return 1'b0;
    mode = rm.prior_rp_axi.arb_mode.get_mirrored_value();
    if (!(mode inside {1, 2})) return 1'b0;
    if (cyc - wait_t0[x][c] >= qos_bound(x)) return 1'b0;
    // Under AXI QoS x's tier is that of its oldest unsent request; a request
    // presented and not yet accepted has none, and its cycles count.
    if (mode == 2) begin
      if (pend_n(x, c) == 0) return 1'b0;
      tx = axi_tier(pend_qos(x, c));
    end
    for (int unsigned y = 0; y < cfg.n_rp; y++) begin
      if (y == x || rp_last_msg[y][c] == 0 || cyc - rp_last_msg[y][c] > 64'(busy_cycles) ||
          pend_n(y, c) == 0 || !eligible(y, aou_cred_class_e'(c)))
        continue;
      if (mode == 2) begin
        ty = axi_tier(rp_last_qos[y][c]);
      end else begin
        tx = same_lane(x, y) ? port_tier(x) : port_tier(lane_of(x));
        ty = same_lane(x, y) ? port_tier(y) : port_tier(lane_of(y));
      end
      if (cyc - pend_t(y, c) >= qos_bound(y)) ty = 3;
      if (ty > tx) return 1'b1;
    end
    return 1'b0;
  endfunction

  // x's oldest unsent write can go (T1-C50, see the header).
  protected function bit write_ready(int unsigned x);
    bit c = cred(x, AOU_CC_WREQ) && cred(x, AOU_CC_WDATA);
    // The remote die counts credit from when it builds the flit that carries it:
    // at most the second flit delivered from then on.
    if (c && !wr_cred[x] && fdi_mon != null) wr_cred_dlv[x] = fdi_mon.n_rx_flits + 2;
    wr_cred[x] = c;
    if (!c || (fdi_mon != null && fdi_mon.n_rx_flits < wr_cred_dlv[x])) return 1'b0;
    if (aw_pend[x].size() == 0 || w_got[x] <= w_need[x] - pend_beats[x]) return 1'b0;
    if (blk != null && blk.blocked()) return 1'b0;
    if (rm != null && rm.prior_rp_axi.arb_mode.get_mirrored_value() inside {1, 2}) return 1'b0;
    foreach (w_ord_rp[i]) if (w_ord_rp[i] == wire_of(x, AOU_CC_WREQ)) return 1'b0;
    if (rp_map != null && rp_map.merged(x)) return 1'b0;
    for (int unsigned y = 0; y < cfg.n_rp; y++)
      if (y != x && wire_of(y, AOU_CC_WREQ) == wire_of(x, AOU_CC_WREQ)) return 1'b0;
    return 1'b1;
  endfunction

  protected function void hold_write(int unsigned x);
    wr_ready[x] = 1'b0;
    passed[x] = 0;
  endfunction

  // The DUT sent a WriteReq of y: every other RP whose write could go was passed.
  protected function void pass(int unsigned y);
    hold_write(y);
    for (int unsigned x = 0; x < cfg.n_rp; x++) begin
      if (!wr_ready[x]) continue;
      aou_rule_log::check("T1-C50", get_type_name());
      passed[x]++;
      if (passed[x] > max_passed) max_passed = passed[x];
      if (passed[x] != PASS_BOUND + 1) continue;
      if (!aou_unjudged::off(AOU_UJ_S, x)) n_c50++;
      `AOU_UJ_RULE_ERROR("T1-C50", AOU_UJ_S, x, $sformatf(
          {"T1-C50: RP%0d's oldest write has its first beat and credit, but the DUT sent ",
           "%0d WriteReqs of other RPs while it waited"}, x, passed[x]))
    end
  endfunction

  // The cycles after which a Normal or Low request of RP x has certainly been
  // promoted: THRESHOLD x (RESOLUTION + 1) + RESOLUTION + 1, twice that on a
  // merged lane; 0 with TIMER_THRESHOLD 0, which makes every request High.
  protected function longint unsigned qos_bound(int unsigned x);
    longint unsigned thr, res, bound;
    thr = rm.prior_timer.timer_threshold.get_mirrored_value();
    res = rm.prior_timer.timer_resolution.get_mirrored_value();
    bound = thr == 0 ? 0 : thr * (res + 1) + res + 1;
    if (rp_map != null && rp_map.merged(x)) bound *= 2;
    return bound;
  endfunction

  // x's requests of class c (WriteReq or ReadReq) accepted and not yet sent,
  // and the AxQOS and acceptance cycle of the oldest.
  protected function int unsigned pend_n(int unsigned x, int c);
    return c == AOU_CC_WREQ ? aw_pend[x].size() : ar_pend[x].size();
  endfunction

  protected function bit [3:0] pend_qos(int unsigned x, int c);
    return c == AOU_CC_WREQ ? aw_pend_qos[x][0] : ar_pend_qos[x][0];
  endfunction

  protected function longint unsigned pend_t(int unsigned x, int c);
    return c == AOU_CC_WREQ ? aw_pend_t[x][0] : ar_pend_t[x][0];
  endfunction

  // The AXI QoS tier of AxQOS q: 3 High (q >= AXI_QOS_TO_HP), 2 Normal
  // (q >= AXI_QOS_TO_NP), 1 Low; HP is tested first, so with HP <= NP the
  // Normal tier is empty (MAS 3.2.1, RDL PRIOR_RP_AXI).
  protected function int unsigned axi_tier(bit [3:0] q);
    if (64'(q) >= rm.prior_rp_axi.axi_qos_to_hp.get_mirrored_value()) return 3;
    if (64'(q) >= rm.prior_rp_axi.axi_qos_to_np.get_mirrored_value()) return 2;
    return 1;
  endfunction

  // The TX lane of local RP x (itself without the asymmetric RP mapping).
  protected function int unsigned lane_of(int unsigned x);
    return rp_map == null ? x : rp_map.lane(x);
  endfunction

  // RP y's Port QoS tier from RPy_PRIOR: 3 High, 2 Normal, 1 or 0 Low (RDL).
  protected function int unsigned port_tier(int unsigned y);
    uvm_reg_data_t p;
    case (y)
      0: p = rm.prior_rp_axi.rp0_prior.get_mirrored_value();
      1: p = rm.prior_rp_axi.rp1_prior.get_mirrored_value();
      2: p = rm.prior_rp_axi.rp2_prior.get_mirrored_value();
      default: p = rm.prior_rp_axi.rp3_prior.get_mirrored_value();
    endcase
    return p == 0 ? 1 : int'(p);
  endfunction

  // The path of RP x's messages of class c for aou_unjudged: requests and
  // WriteData come from its S port, responses from its M port.
  protected static function aou_uj_path_e uj_path(int c);
    return c inside {AOU_CC_RDATA, AOU_CC_WRESP} ? AOU_UJ_M : AOU_UJ_S;
  endfunction

  // The DUT sent a message of another class within the last busy_cycles:
  // its TX may be giving that class the bandwidth, so the stall does not count.
  protected function bit busy_other(int c);
    for (int c2 = 0; c2 < AOU_CC_NUM; c2++)
      if (c2 != c && last_msg[c2] != 0 && cyc - last_msg[c2] <= 64'(busy_cycles)) return 1'b1;
    return 1'b0;
  endfunction

  // Ports the asymmetric RP mapping merges onto one lane share its credit and
  // send their writes one at a time (MAS 3.10.4): one waiting for the other is
  // not a lack of independence between RPs.
  function bit same_lane(int unsigned x, int unsigned y);
    return rp_map != null && rp_map.lane(x) == rp_map.lane(y);
  endfunction

  // report_c01 and report_c02 are called only for an RP that judge() picked
  // among the paths still judged, so the stand-down macro below always
  // reports an error here; it is used for uniformity with the other rules.
  protected function void report_c01(int c, int x, bit st[AOU_RP_MAX], string why[AOU_RP_MAX]);
    string cn = aou_cc_name(aou_cred_class_e'(c));
    // x may be waiting behind a lane-mate without credit.
    for (int unsigned y = 0; y < cfg.n_rp; y++) if (y != x && st[y] && same_lane(x, y)) return;
    for (int unsigned y = 0; y < cfg.n_rp; y++) begin
      if (y == x || !st[y] || same_lane(x, y)) continue;
      rep[c] = 1'b1;
      n_c01++;
      `AOU_UJ_RULE_ERROR("T1-C01", uj_path(c), x, $sformatf(
          {"T1-C01: RP%0d %s blocked %0d cycles: credit (%0d granules) and a queued %s, ",
           "no %s sent on any RP, while %s"},
          x, cn, stall[c], cred_held(x, c), cn, cn, why[y]))
      return;
    end
  endfunction

  protected function void report_c02(int c, int x);
    string cn = aou_cc_name(aou_cred_class_e'(c));
    rep[c] = 1'b1;
    n_c02++;
    `AOU_UJ_RULE_ERROR("T1-C02", uj_path(c), x, $sformatf(
        {"T1-C02: RP%0d has credit (%0d granules) and a queued %s, but no %s was sent on any ",
         "RP for %0d cycles"}, x, cred_held(x, c), cn, cn, stall[c]))
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info(get_type_name(), $sformatf(
        {"longest eligible stall per class (cycles; WREQ RREQ WDATA RDATA WRESP): %p; ",
         "T1-C01 %0d, T1-C02 %0d"}, longest, n_c01, n_c02), UVM_LOW)
    `uvm_info(get_type_name(), $sformatf(
        {"longest per-RP wait per class (cycles; WREQ RREQ WDATA RDATA WRESP): ",
         "%0d %0d %0d %0d %0d on RPs %0d %0d %0d %0d %0d; ",
         "T1-C43 %0d (bound %0d; %0d request cycles outranked under QoS not counted)"},
        longest_rp_wait[0], longest_rp_wait[1], longest_rp_wait[2],
        longest_rp_wait[3], longest_rp_wait[4], longest_rp[0], longest_rp[1], longest_rp[2],
        longest_rp[3], longest_rp[4], n_c43, starve_cycles, n_qos_skip), UVM_LOW)
    `uvm_info(get_type_name(), $sformatf(
        "longest per-RP wait per class ended at (WREQ RREQ WDATA RDATA WRESP): %0t %0t %0t %0t %0t",
        longest_at[0], longest_at[1], longest_at[2], longest_at[3], longest_at[4]), UVM_LOW)
    `uvm_info(get_type_name(), $sformatf(
        "most WriteReqs of other RPs sent past a write that can go: %0d of %0d allowed; T1-C50 %0d",
        max_passed, PASS_BOUND, n_c50), UVM_LOW)
  endfunction
endclass
