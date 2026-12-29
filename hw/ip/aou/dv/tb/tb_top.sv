// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc
// Derived from PR #80 tb/aou_tb_top.sv (VNCHIPLabs, Apache-2.0): clocks, reset
// release and the DUT's bring-up tie-offs.
//
// T1 top (tb_top, no ports): AOU_TOP as u_dut against layered models. Build
// configuration comes from defines (aou_sim_cfg.toml targets; Makefile CONFIG): AOU_RP_COUNT, AOU_RP<n>_DATA_W (per RP; default
// AOU_RP_DATA_W), AOU_FDI_CONFIG, AOU_TX_NXT_PACKING (TX_NXT_PACKING_EN, default 0), TWO_PHY for the
// two-PHY FDI configurations, and
// AOU_RX_FIFO_ALT for non-default RX FIFO depths (granules for W and R) with the
// request/response register slices off
// (aou_t1_env_pkg::AOU_T1_RX_DEPTH). Every interface is registered in
// uvm_config_db under scope "*" (docs/AOU_TB_ARCH.adoc) by the SV-UVM harness
// block at the end (`ifdef UVM), which also compiles the test classes
// (uvm/tests/aou_tests.sv) and calls run_test().

`timescale 1ns/1ps

`ifndef AOU_RP_COUNT
`define AOU_RP_COUNT 1
`endif
`ifndef AOU_RP_DATA_W
`define AOU_RP_DATA_W 512
`endif
`ifndef AOU_RP0_DATA_W
`define AOU_RP0_DATA_W `AOU_RP_DATA_W
`endif
`ifndef AOU_RP1_DATA_W
`define AOU_RP1_DATA_W `AOU_RP_DATA_W
`endif
`ifndef AOU_RP2_DATA_W
`define AOU_RP2_DATA_W `AOU_RP_DATA_W
`endif
`ifndef AOU_RP3_DATA_W
`define AOU_RP3_DATA_W `AOU_RP_DATA_W
`endif
`ifndef AOU_FDI_CONFIG
`define AOU_FDI_CONFIG 1
`endif
`ifndef AOU_TX_NXT_PACKING
`define AOU_TX_NXT_PACKING 0
`endif

module tb_top;
  import uvm_pkg::*;

  localparam int RP_COUNT   = `AOU_RP_COUNT;
  localparam int RPW0       = `AOU_RP0_DATA_W;
  localparam int RPW1       = `AOU_RP1_DATA_W;
  localparam int RPW2       = `AOU_RP2_DATA_W;
  localparam int RPW3       = `AOU_RP3_DATA_W;
  // The DUT sizes every RP's data ports to the widest of all four parameters
  // (RP_AXI_DATA_WD_MAX); a narrower RP uses the low bits of its slot.
  localparam int RPW01      = (RPW0 > RPW1) ? RPW0 : RPW1;
  localparam int RPW23      = (RPW2 > RPW3) ? RPW2 : RPW3;
  localparam int RP_DATA_W  = (RPW01 > RPW23) ? RPW01 : RPW23;
  function automatic int rp_w(int r);
    return (r == 0) ? RPW0 : (r == 1) ? RPW1 : (r == 2) ? RPW2 : RPW3;
  endfunction
  localparam int FDI_CFG    = `AOU_FDI_CONFIG;
  localparam int NXT_PACK   = `AOU_TX_NXT_PACKING;
  localparam int BUS_W      = ucie_fdi_pkg::BUS_W;  // the UCIe model's mainband width
  localparam int AXI_W      = 1024;
  localparam int WD0 = (FDI_CFG == 0 || FDI_CFG == 3) ? 256 : (FDI_CFG == 2) ? 1024 :
                       (FDI_CFG == 5) ? 2048 : 512;
`ifdef TWO_PHY
  localparam int WD1 = (FDI_CFG == 4) ? 1024 : 512;
  localparam bit TWO_PHY_BUILD = 1'b1;
`else
  localparam bit TWO_PHY_BUILD = 1'b0;
`endif

  // The RTL does not cross-check FDI_CONFIG against TWO_PHY.
  initial begin
    if (TWO_PHY_BUILD != (FDI_CFG == 3 || FDI_CFG == 4))
      $fatal(1, "FDI_CONFIG=%0d does not match TWO_PHY=%0b", FDI_CFG, TWO_PHY_BUILD);
  end

  // ---------------------------------------------------------------------------
  // Clocks and resets: 1 GHz core/FDI clock; the APB clock is 100 MHz unless
  // +pclk_ps=<period in ps> sets another PCLK:CLK ratio (the bridge is
  // asynchronous, so any ratio is legal).
  // ---------------------------------------------------------------------------
  logic clk;
  logic pclk;
  logic rst_n;
  logic prst_n;
  logic por_n;
  int unsigned pclk_ps = 10000;

  initial clk = 1'b0;
  always #0.5 clk = ~clk;
  initial begin
    pclk = 1'b0;
    void'($value$plusargs("pclk_ps=%d", pclk_ps));
    if (pclk_ps < 2) $fatal(1, "+pclk_ps=%0d: the PCLK period must be at least 2 ps", pclk_ps);
    if (pclk_ps != 10000) $info("PCLK period %0d ps (CLK 1000 ps)", pclk_ps);
    forever #(pclk_ps / 2000.0) pclk = ~pclk;
  end

  // +rtl_asserts=1 marks a run of the ASSERTION_ON regression (plan 11.18): it is
  // valid only on a build that compiled the RTL's assertions (make RTL_ASSERT=1).
  int unsigned rtl_asserts = 0;
  initial begin
    void'($value$plusargs("rtl_asserts=%d", rtl_asserts));
`ifdef ASSERTION_ON
    if (rtl_asserts != 0) `uvm_info("tb_top", "RTL ASSERTION_ON checks compiled in", UVM_LOW)
`else
    if (rtl_asserts != 0)
      `uvm_fatal("tb_top", "+rtl_asserts=1 needs the RTL assertions (make RTL_ASSERT=1)")
`endif
  end

  // Power-on reset, at least 25 cycles of each clock; the reset agent adds
  // mid-test resets through rst.
  initial begin
    por_n = 1'b0;
    fork
      repeat (25) @(posedge pclk);
      repeat (25) @(posedge clk);
    join
    por_n = 1'b1;
  end

  aou_rst_if rst (.clk(clk), .pclk(pclk));
  assign rst_n = por_n & rst.resetn;
  assign prst_n = por_n & rst.presetn;
  assign rst.rst_n = rst_n;
  assign rst.prst_n = prst_n;
  assign rst.core_rst_n = u_dut.u_aou_core_top.w_DFTED_sw_resetn;
  assign rst.apb_psel = apb.psel;
  assign rst.apb_write = apb.psel & apb.pwrite;
  assign rst.apb_addr = 32'(apb.paddr);
  assign rst.apb_wdata = apb.pwdata;
  assign rst.apb_bridge_idle =
      u_dut.u_aou_core_top.u_async_apb_bridge.u_async_apb_bridge_si.r_si_crt_st == 2'b00 &&
      !u_dut.u_aou_core_top.u_async_apb_bridge.u_async_apb_bridge_si.r_si_req_clks &&
      !u_dut.u_aou_core_top.u_async_apb_bridge.u_async_apb_bridge_si.w_mi_done_clks &&
      u_dut.u_aou_core_top.u_async_apb_bridge.u_async_apb_bridge_mi.r_mi_crt_st == 2'b00 &&
      !u_dut.u_aou_core_top.u_async_apb_bridge.u_async_apb_bridge_mi.r_mi_done_clkm &&
      !u_dut.u_aou_core_top.u_async_apb_bridge.u_async_apb_bridge_mi.w_si_req_clkm;
  assign rst.rx_w_pend = 8'(u_dut.u_aou_core_top.w_aou_rx_wlast_gen_wvalid);
  assign rst.rx_pend = 8'(u_dut.u_aou_core_top.w_aou_rx_wlast_gen_awvalid) |
                       8'(u_dut.u_aou_core_top.w_aou_rx_wlast_gen_wvalid) |
                       8'(u_dut.u_aou_core_top.w_aou_rx_axi_mm_arvalid) |
                       8'(u_dut.u_aou_core_top.w_aou_rx_axi_s_rvalid) |
                       8'(u_dut.u_aou_core_top.w_early_bresp_ctrl_bvalid);
  assign rst.rx_msgcrdt_valid = u_dut.u_aou_core_top.u_aou_core.w_rxcore_msgcrdt_valid;
  assign rst.rx_msgcrdt = {u_dut.u_aou_core_top.u_aou_core.w_rxcore_msgcrdt_rp,
                           u_dut.u_aou_core_top.u_aou_core.w_rxcore_msgcrdt_wrespcred,
                           u_dut.u_aou_core_top.u_aou_core.w_rxcore_msgcrdt_rdatacred,
                           u_dut.u_aou_core_top.u_aou_core.w_rxcore_msgcrdt_wdatacred,
                           u_dut.u_aou_core_top.u_aou_core.w_rxcore_msgcrdt_rreqcred,
                           u_dut.u_aou_core_top.u_aou_core.w_rxcore_msgcrdt_wreqcred};
  // The reset of the DUT's AXI port logic (AOU_CORE and the RX FIFOs, every S and
  // M port pin): the core reset, I_RESETN and AOU_SW_RESET. Either reset loses the AXI transactions in flight
  // or queued in the core (MAS 7.3.6, integration guide 3.1.1), and the SoC must
  // reset the AXI managers and subordinates on the AoU ports with it or let them
  // recover. The bench models the reset: the local AXI agents and Arm's Axi4PC on
  // the DUT's ports share this reset, so a software reset is a bus reset to them.
  wire axi_port_rst_n = rst.core_rst_n;
  aou_axi4pc_ctl_if axi4pc_ctl (.clk(clk));
  initial axi4pc_ctl.chk_scope = $sformatf("%m.g_axi4pc");

  // ---------------------------------------------------------------------------
  // Interfaces
  // ---------------------------------------------------------------------------
  aou_axi_bus_if #(.DATA_W(AXI_W)) s_axi [RP_COUNT] (.clk(clk), .resetn(axi_port_rst_n));
  aou_axi_bus_if #(.DATA_W(AXI_W)) m_axi [RP_COUNT] (.clk(clk), .resetn(axi_port_rst_n));
  ucie_fdi_mb_if  #(.DATA_W(BUS_W)) fdi_mb0 (.clk(clk), .rst_n(rst_n));
`ifdef TWO_PHY
  ucie_fdi_mb_if  #(.DATA_W(BUS_W)) fdi_mb1 (.clk(clk), .rst_n(rst_n));
`endif
  ucie_fdi_lsm_if                   fdi_lsm (.clk(clk), .rst_n(rst_n));
  aou_bringup_if                   fdi_brg (.clk(clk), .rst_n(rst_n));
  aou_apb_if #(.ADDR_W(32), .DATA_W(32)) apb (.pclk(pclk), .presetn(prst_n));
  aou_status_if                    status ();
  aou_irq_if                       irq (.clk(clk));
  aou_fdi_checker_if               fdi_chk (.clk(clk));

  // ---------------------------------------------------------------------------
  // AXI: per-RP interfaces to the DUT's packed [RP_COUNT-1:0] ports. Each RP is
  // connected at its own width, as a narrower bus plugged into the DUT's wider
  // slot: the DUT inputs above it are tied to 0, its outputs there are unread.
  // ---------------------------------------------------------------------------
  localparam int SW = RP_DATA_W / 8;

  logic [RP_COUNT-1:0][9:0]           s_awid, s_arid, s_bid, s_rid;
  logic [RP_COUNT-1:0][63:0]          s_awaddr, s_araddr;
  logic [RP_COUNT-1:0][7:0]           s_awlen, s_arlen;
  logic [RP_COUNT-1:0][2:0]           s_awsize, s_arsize, s_awprot, s_arprot;
  logic [RP_COUNT-1:0][1:0]           s_awburst, s_arburst, s_bresp, s_rresp;
  logic [RP_COUNT-1:0][3:0]           s_awcache, s_arcache, s_awqos, s_arqos;
  logic [RP_COUNT-1:0]                s_awlock, s_arlock, s_awvalid, s_awready, s_arvalid,
                                      s_arready, s_wlast, s_wvalid, s_wready, s_bvalid,
                                      s_bready, s_rlast, s_rvalid, s_rready;
  logic [RP_COUNT-1:0][RP_DATA_W-1:0] s_wdata, s_rdata;
  logic [RP_COUNT-1:0][SW-1:0]        s_wstrb;
  // AXI USER, 16 bits (AoU v0.8 Table 31): the DUT takes AWUSER/ARUSER/WUSER
  // on the S port and BUSER/RUSER on the M port and sends them as FLEX; the
  // FLEX of the messages it receives comes out as M-port AWUSER/ARUSER/WUSER
  // and S-port BUSER/RUSER.
  logic [RP_COUNT-1:0][15:0]          s_awuser, s_aruser, s_wuser, s_buser, s_ruser;
  logic [RP_COUNT-1:0][15:0]          m_awuser, m_aruser, m_wuser, m_buser, m_ruser;

  logic [RP_COUNT-1:0][9:0]           m_awid, m_arid, m_bid, m_rid;
  logic [RP_COUNT-1:0][63:0]          m_awaddr, m_araddr;
  logic [RP_COUNT-1:0][7:0]           m_awlen, m_arlen;
  logic [RP_COUNT-1:0][2:0]           m_awsize, m_arsize, m_awprot, m_arprot;
  logic [RP_COUNT-1:0][1:0]           m_awburst, m_arburst, m_bresp, m_rresp;
  logic [RP_COUNT-1:0][3:0]           m_awcache, m_arcache, m_awqos, m_arqos;
  logic [RP_COUNT-1:0]                m_awlock, m_arlock, m_awvalid, m_awready, m_arvalid,
                                      m_arready, m_wlast, m_wvalid, m_wready, m_bvalid,
                                      m_bready, m_rlast, m_rvalid, m_rready;
  logic [RP_COUNT-1:0][RP_DATA_W-1:0] m_wdata, m_rdata;
  logic [RP_COUNT-1:0][SW-1:0]        m_wstrb;

  for (genvar r = 0; r < RP_COUNT; r++) begin : g_rp
    localparam int W = rp_w(r);
    assign s_axi[r].hw_resetn = rst_n;
    assign m_axi[r].hw_resetn = rst_n;
    // S port: the manager agent drives AW/W/AR and BREADY/RREADY.
    assign s_awid[r]    = s_axi[r].awid;
    assign s_awaddr[r]  = s_axi[r].awaddr;
    assign s_awlen[r]   = s_axi[r].awlen;
    assign s_awsize[r]  = s_axi[r].awsize;
    assign s_awburst[r] = s_axi[r].awburst;
    assign s_awlock[r]  = s_axi[r].awlock;
    assign s_awcache[r] = s_axi[r].awcache;
    assign s_awprot[r]  = s_axi[r].awprot;
    assign s_awqos[r]   = s_axi[r].awqos;
    assign s_awuser[r]  = s_axi[r].awuser;
    assign s_awvalid[r] = s_axi[r].awvalid;
    assign s_axi[r].awready = s_awready[r];
    assign s_wdata[r]   = RP_DATA_W'(s_axi[r].wdata[W-1:0]);
    assign s_wstrb[r]   = SW'(s_axi[r].wstrb[W/8-1:0]);
    assign s_wlast[r]   = s_axi[r].wlast;
    assign s_wuser[r]   = s_axi[r].wuser;
    assign s_wvalid[r]  = s_axi[r].wvalid;
    assign s_axi[r].wready = s_wready[r];
    assign s_axi[r].bid    = s_bid[r];
    assign s_axi[r].bresp  = s_bresp[r];
    assign s_axi[r].buser  = s_buser[r];
    assign s_axi[r].bvalid = s_bvalid[r];
    assign s_bready[r]  = s_axi[r].bready;
    assign s_arid[r]    = s_axi[r].arid;
    assign s_araddr[r]  = s_axi[r].araddr;
    assign s_arlen[r]   = s_axi[r].arlen;
    assign s_arsize[r]  = s_axi[r].arsize;
    assign s_arburst[r] = s_axi[r].arburst;
    assign s_arlock[r]  = s_axi[r].arlock;
    assign s_arcache[r] = s_axi[r].arcache;
    assign s_arprot[r]  = s_axi[r].arprot;
    assign s_arqos[r]   = s_axi[r].arqos;
    assign s_aruser[r]  = s_axi[r].aruser;
    assign s_arvalid[r] = s_axi[r].arvalid;
    assign s_axi[r].arready = s_arready[r];
    assign s_axi[r].rid    = s_rid[r];
    assign s_axi[r].rdata  = AXI_W'(s_rdata[r][W-1:0]);
    assign s_axi[r].rresp  = s_rresp[r];
    assign s_axi[r].rlast  = s_rlast[r];
    assign s_axi[r].ruser  = s_ruser[r];
    assign s_axi[r].rvalid = s_rvalid[r];
    assign s_rready[r]  = s_axi[r].rready;

    // M port: the subordinate agent drives AWREADY/WREADY/ARREADY and B/R.
    assign m_axi[r].awid    = m_awid[r];
    assign m_axi[r].awaddr  = m_awaddr[r];
    assign m_axi[r].awlen   = m_awlen[r];
    assign m_axi[r].awsize  = m_awsize[r];
    assign m_axi[r].awburst = m_awburst[r];
    assign m_axi[r].awlock  = m_awlock[r];
    assign m_axi[r].awcache = m_awcache[r];
    assign m_axi[r].awprot  = m_awprot[r];
    assign m_axi[r].awqos   = m_awqos[r];
    assign m_axi[r].awuser  = m_awuser[r];
    assign m_axi[r].awvalid = m_awvalid[r];
    assign m_awready[r] = m_axi[r].awready;
    assign m_axi[r].wdata   = AXI_W'(m_wdata[r][W-1:0]);
    assign m_axi[r].wstrb   = (AXI_W / 8)'(m_wstrb[r][W/8-1:0]);
    assign m_axi[r].wlast   = m_wlast[r];
    assign m_axi[r].wuser   = m_wuser[r];
    assign m_axi[r].wvalid  = m_wvalid[r];
    assign m_wready[r]  = m_axi[r].wready;
    assign m_bid[r]     = m_axi[r].bid;
    assign m_bresp[r]   = m_axi[r].bresp;
    assign m_buser[r]   = m_axi[r].buser;
    assign m_bvalid[r]  = m_axi[r].bvalid;
    assign m_axi[r].bready  = m_bready[r];
    assign m_axi[r].arid    = m_arid[r];
    assign m_axi[r].araddr  = m_araddr[r];
    assign m_axi[r].arlen   = m_arlen[r];
    assign m_axi[r].arsize  = m_arsize[r];
    assign m_axi[r].arburst = m_arburst[r];
    assign m_axi[r].arlock  = m_arlock[r];
    assign m_axi[r].arcache = m_arcache[r];
    assign m_axi[r].arprot  = m_arprot[r];
    assign m_axi[r].arqos   = m_arqos[r];
    assign m_axi[r].aruser  = m_aruser[r];
    assign m_axi[r].arvalid = m_arvalid[r];
    assign m_arready[r] = m_axi[r].arready;
    assign m_rid[r]     = m_axi[r].rid;
    assign m_rdata[r]   = RP_DATA_W'(m_axi[r].rdata[W-1:0]);
    assign m_rresp[r]   = m_axi[r].rresp;
    assign m_rlast[r]   = m_axi[r].rlast;
    assign m_ruser[r]   = m_axi[r].ruser;
    assign m_rvalid[r]  = m_axi[r].rvalid;
    assign m_axi[r].rready  = m_rready[r];

`ifndef AOU_T1_AXI_AGENTS
    // No AXI agents yet: the S port stays idle, the M port accepts requests
    // and never responds.
    assign s_axi[r].awid = '0;    assign s_axi[r].awaddr = '0;  assign s_axi[r].awlen = '0;
    assign s_axi[r].awsize = '0;  assign s_axi[r].awburst = '0; assign s_axi[r].awlock = '0;
    assign s_axi[r].awcache = '0; assign s_axi[r].awprot = '0;  assign s_axi[r].awqos = '0;
    assign s_axi[r].awuser = '0;  assign s_axi[r].awvalid = 1'b0;
    assign s_axi[r].wdata = '0;   assign s_axi[r].wstrb = '0;   assign s_axi[r].wlast = 1'b0;
    assign s_axi[r].wuser = '0;   assign s_axi[r].wvalid = 1'b0;
    assign s_axi[r].bready = 1'b1;
    assign s_axi[r].arid = '0;    assign s_axi[r].araddr = '0;  assign s_axi[r].arlen = '0;
    assign s_axi[r].arsize = '0;  assign s_axi[r].arburst = '0; assign s_axi[r].arlock = '0;
    assign s_axi[r].arcache = '0; assign s_axi[r].arprot = '0;  assign s_axi[r].arqos = '0;
    assign s_axi[r].aruser = '0;  assign s_axi[r].arvalid = 1'b0;
    assign s_axi[r].rready = 1'b1;
    assign m_axi[r].awready = 1'b1;
    assign m_axi[r].wready = 1'b1;
    assign m_axi[r].bid = '0;     assign m_axi[r].bresp = '0;   assign m_axi[r].buser = '0;
    assign m_axi[r].bvalid = 1'b0;
    assign m_axi[r].arready = 1'b1;
    assign m_axi[r].rid = '0;     assign m_axi[r].rdata = '0;   assign m_axi[r].rresp = '0;
    assign m_axi[r].rlast = 1'b0; assign m_axi[r].ruser = '0;   assign m_axi[r].rvalid = 1'b0;
`endif
  end

  // ---------------------------------------------------------------------------
  // FDI: the mainband interfaces are BUS_W wide; the DUT uses the low WD bits.
  // ---------------------------------------------------------------------------
  // The DUT has none of the FDI's other Protocol Layer outputs: its lp_stream
  // is tied to Stack 0 Streaming (UCIe r3.0 10.2.1 allows the tie-off), the
  // rest idle. The Adapter outputs it has no pins for stay open.
  logic [WD0-1:0] lp0_data;
  assign fdi_mb0.lp_data = BUS_W'(lp0_data);
  assign fdi_mb0.rx_active = fdi_lsm.pl_rx_active_req && fdi_lsm.lp_rx_active_sts;
  assign fdi_mb0.lp_stream = ucie_fdi_pkg::UCIE_STREAM_S0_STREAMING;
  assign fdi_mb0.lp_corrupt_crc = 1'b0;
  assign fdi_mb0.lp_dllp = '0;
  assign fdi_mb0.lp_dllp_valid = 1'b0;
  assign fdi_mb0.lp_dllp_ofc = 1'b0;
  assign fdi_mb0.lp_retimer_crd = 1'b0;
`ifdef TWO_PHY
  logic [WD1-1:0] lp1_data;
  assign fdi_mb1.lp_data = BUS_W'(lp1_data);
  assign fdi_mb1.rx_active = fdi_lsm.pl_rx_active_req && fdi_lsm.lp_rx_active_sts;
  assign fdi_mb1.lp_stream = ucie_fdi_pkg::UCIE_STREAM_S0_STREAMING;
  assign fdi_mb1.lp_corrupt_crc = 1'b0;
  assign fdi_mb1.lp_dllp = '0;
  assign fdi_mb1.lp_dllp_valid = 1'b0;
  assign fdi_mb1.lp_dllp_ofc = 1'b0;
  assign fdi_mb1.lp_retimer_crd = 1'b0;
`endif

  // Core-to-bringup triggers for the bringup reference model and the status
  // interface. AOU_TOP keeps the activation state and LinkReset request
  // internal, so they are read from its wires.
  assign fdi_brg.int_req_linkreset = u_dut.w_aou_req_linkreset;
  assign fdi_brg.act_st_disabled   = status.activate_st_disabled;
  assign fdi_brg.sw_reset          = u_dut.w_sw_reset;
  assign fdi_brg.int_activate_start = status.int_activate_start;
  assign fdi_brg.int_fdi_link_down  = status.int_fdi_link_down;
  assign status.activate_st_disabled = u_dut.w_aou_activate_st_disabled;
  assign status.activate_st_enabled  = u_dut.w_aou_activate_st_enabled;
  assign status.o_aou_req_linkreset  = u_dut.w_aou_req_linkreset;

  assign irq.rst_n                = rst_n;
  assign irq.int_req_linkreset    = status.req_linkreset;
  assign irq.int_si0_id_mismatch  = status.int_si0_id_mismatch;
  assign irq.int_mi0_id_mismatch  = status.int_mi0_id_mismatch;
  assign irq.int_early_resp_err   = status.int_early_resp_err;
  assign irq.int_early_wdt_err    = status.int_early_wdt_err;
  assign irq.int_activate_start   = status.int_activate_start;
  assign irq.int_deactivate_start = status.int_deactivate_start;
  assign irq.int_fdi_link_down    = status.int_fdi_link_down;
  assign irq.act_st_disabled      = status.activate_st_disabled;
  assign irq.act_st_enabled       = status.activate_st_enabled;
  assign irq.slv_rid_agg          = u_dut.u_aou_core_top.u_aou_core.O_AXI_SLV_RID_MISMATCH_ERROR;
  assign irq.slv_bid_agg          = u_dut.u_aou_core_top.u_aou_core.O_AXI_SLV_BID_MISMATCH_ERROR;

  // Write-transaction watchdog taps (aou_wdt_if): each RP's early-response
  // controller ports, the SFR's watchdog outputs and status registers, and the
  // SFR's core-clock APB port.
`define AOU_WDT_SFR u_dut.u_aou_core_top.u_aou_core.u_aou_core_sfr
`define AOU_WDT_CTRL(R) \
    u_dut.u_aou_core_top.u_aou_core.gen_aou_core_rp[R].u_aou_core_rp.u_aou_early_bresp_s_ctrl
  aou_wdt_if wdt (.clk(clk));
  assign wdt.core_rst_n = rst.core_rst_n;
  assign wdt.rst_n      = rst_n;
  for (genvar r = 0; r < 4; r++) begin : g_wdt
    if (r < RP_COUNT) begin : g_rp
      assign wdt.aw_hs[r] = `AOU_WDT_CTRL(r).I_AXI_S_AWVALID & `AOU_WDT_CTRL(r).O_AXI_S_AWREADY;
      assign wdt.b_hs[r]  = `AOU_WDT_CTRL(r).I_AXI_M_BVALID & `AOU_WDT_CTRL(r).O_AXI_M_BREADY;
    end else begin : g_none
      assign wdt.aw_hs[r] = 1'b0;
      assign wdt.b_hs[r]  = 1'b0;
    end
  end
  assign wdt.en = {`AOU_WDT_SFR.O_WRITE_EARLY_RESPONSE_RP3_WDT_EN,
                   `AOU_WDT_SFR.O_WRITE_EARLY_RESPONSE_RP2_WDT_EN,
                   `AOU_WDT_SFR.O_WRITE_EARLY_RESPONSE_RP1_WDT_EN,
                   `AOU_WDT_SFR.O_WRITE_EARLY_RESPONSE_RP0_WDT_EN};
  assign wdt.thr  = `AOU_WDT_SFR.O_WRITE_EARLY_RESPONSE_WDT_THRESHOLD;
  assign wdt.mask = `AOU_WDT_SFR.O_AOU_INTERRUPT_MASK_INT_EARLY_WDT_MASK;
  assign wdt.status = {`AOU_WDT_SFR.r_write_early_response_rp3_wdt_trans_timeout_err,
                       `AOU_WDT_SFR.r_write_early_response_rp2_wdt_trans_timeout_err,
                       `AOU_WDT_SFR.r_write_early_response_rp1_wdt_trans_timeout_err,
                       `AOU_WDT_SFR.r_write_early_response_rp0_wdt_trans_timeout_err};
  assign wdt.pin     = status.int_early_wdt_err;
  assign wdt.ints    = {status.int_early_wdt_err, status.int_fdi_link_down,
                        status.int_deactivate_start, status.int_activate_start,
                        status.int_early_resp_err, status.int_mi0_id_mismatch,
                        status.int_si0_id_mismatch, status.req_linkreset};
  assign wdt.psel    = `AOU_WDT_SFR.I_PSEL;
  assign wdt.penable = `AOU_WDT_SFR.I_PENABLE;
  assign wdt.pwrite  = `AOU_WDT_SFR.I_PWRITE;
  assign wdt.paddr   = `AOU_WDT_SFR.I_PADDR[15:0];
  assign wdt.pwdata  = `AOU_WDT_SFR.I_PWDATA;
  assign wdt.prdata  = `AOU_WDT_SFR.O_PRDATA;
  assign wdt.pready  = `AOU_WDT_SFR.O_PREADY;
`undef AOU_WDT_SFR
`undef AOU_WDT_CTRL

  // RX granule store taps (aou_rx_gs_if): each RP's WriteData and ReadData
  // store handing a complete message, as raw granules, to its output buffer.
`define AOU_GS_RP(R) u_dut.u_aou_core_top.gen_aou_fifo_rp[R].u_aou_fifo_rp
  aou_rx_gs_if gs (.clk(clk));
  for (genvar r = 0; r < 4; r++) begin : g_gs
    if (r < RP_COUNT) begin : g_rp
      assign gs.valid[0][r] = `AOU_GS_RP(r).u_aou_rx_w_store.w_out_svalid;
      assign gs.g[0][r]     = `AOU_GS_RP(r).u_aou_rx_w_store.w_msg_g;
      assign gs.valid[1][r] = `AOU_GS_RP(r).u_aou_rx_r_store.w_out_svalid;
      assign gs.g[1][r]     = `AOU_GS_RP(r).u_aou_rx_r_store.w_msg_g;
    end else begin : g_none
      assign gs.valid[0][r] = 1'b0;
      assign gs.g[0][r]     = '0;
      assign gs.valid[1][r] = 1'b0;
      assign gs.g[1][r]     = '0;
    end
  end
`undef AOU_GS_RP

  // TX lane taps (aou_tx_lane_if), for coverage only: what the TX core takes
  // into its flit buffer per cycle, and the request arbiters with their second lane.
`define AOU_TXC u_dut.u_aou_core_top.u_aou_core.u_aou_tx_core
`define AOU_TXB `AOU_TXC.u_aou_tx_axi_buffer
  aou_tx_lane_if tx_lane (.clk(clk));
  assign tx_lane.take = {`AOU_TXC.w_aou_fifo_b_hs, `AOU_TXC.w_aou_fifo_r_hs,
                         `AOU_TXC.w_aou_fifo_w_hs, `AOU_TXC.w_aou_fifo_ar_hs,
                         `AOU_TXC.w_aou_fifo_aw_hs};
  assign tx_lane.extra[0] = 3'(`AOU_TXC.w_aou_fifo_aw_x_valid);
  assign tx_lane.extra[1] = 3'(`AOU_TXC.w_aou_fifo_ar_x_valid);
  assign tx_lane.extra[2] = 3'($countones(`AOU_TXC.w_aou_fifo_w_x_valid));
  assign tx_lane.extra[3] = 3'($countones(`AOU_TXC.w_aou_fifo_r_x_valid));
  assign tx_lane.extra[4] = 3'(`AOU_TXC.w_aou_fifo_b_x_valid);
  // RDLEN 2 is a 1024-bit ReadData.
  always_comb begin
    tx_lane.rdata_1024 = 3'(`AOU_TXC.w_aou_fifo_rdlen == 2'b10);
    for (int k = 0; k < $bits(`AOU_TXC.w_aou_fifo_r_x_valid); k++)
      if (`AOU_TXC.w_aou_fifo_r_x_valid[k] && `AOU_TXC.w_aou_fifo_r_x_rdlen[k] == 2'b10)
        tx_lane.rdata_1024++;
  end
  assign tx_lane.arb_mode       = `AOU_TXB.w_arb_mode;
  assign tx_lane.req_take[0]    = `AOU_TXB.u_aou_aw_w_aligner.O_S_AWREADY;
  assign tx_lane.req[0]         = 4'(`AOU_TXB.w_aou_tx_aw_req);
  assign tx_lane.req_granted[0] = 4'(`AOU_TXB.w_granted_aw_rp);
  assign tx_lane.req_second[0]  = 4'(`AOU_TXB.w_aw_x_rdy);
  assign tx_lane.req_qos[0]     = 8'(`AOU_TXB.w_aou_aw_rp_qos);
  assign tx_lane.req_take[1]    = `AOU_TXB.w_aou_tx_fifo_m_axi_arvalid &
                                  `AOU_TXB.w_aou_tx_fifo_m_axi_arready;
  assign tx_lane.req[1]         = 4'(`AOU_TXB.w_aou_tx_ar_req);
  assign tx_lane.req_granted[1] = 4'(`AOU_TXB.w_granted_ar_rp);
  assign tx_lane.req_second[1]  = 4'(`AOU_TXB.w_ar_x_rdy);
  assign tx_lane.req_qos[1]     = 8'(`AOU_TXB.w_aou_ar_rp_qos);
  // A WriteData wider than 256 bits (WDLEN != 0) taken in the first WriteData
  // slot while an open 256-bit burst of another RP has a beat to send and is
  // older, or the wider beat is the first of a new write.
`define AOU_TXA `AOU_TXB.u_aou_aw_w_aligner
  always_comb begin
    tx_lane.w_pass = 2'd0;
    for (int g = 0; g < $bits(`AOU_TXA.r_wbusy); g++)
      if (`AOU_TXA.w_w_grant[g] && `AOU_TXA.I_M_WREADY && `AOU_TXA.I_S_WDLEN[g] != 2'b00)
        for (int q = 0; q < $bits(`AOU_TXA.r_wbusy); q++)
          if (q != g && `AOU_TXA.w_w_req[q] && `AOU_TXA.I_S_WDLEN[q] == 2'b00 &&
              (!`AOU_TXA.r_wbusy[g] || `AOU_TXA.r_w_older[q][g]))
            tx_lane.w_pass = `AOU_TXA.r_wbusy[g] ? 2'd1 : 2'd2;
  end
`undef AOU_TXA
`undef AOU_TXB
`undef AOU_TXC

  AOU_TOP #(
      .RP_COUNT       (RP_COUNT),
      .FDI_CONFIG     (FDI_CFG),
      .RP0_AXI_DATA_WD(RPW0),
      .RP1_AXI_DATA_WD(RPW1),
      .RP2_AXI_DATA_WD(RPW2),
      .RP3_AXI_DATA_WD(RPW3),
      .TX_NXT_PACKING_EN(NXT_PACK),
      // The checkers take one S-port and one M-port limit for every RP
      // (aou_t1_env_pkg), so every RP is built with the same values.
      .RP0_S_RD_MO_CNT    (aou_t1_env_pkg::AOU_T1_S_MO_CNT),
      .RP0_S_WR_MO_CNT    (aou_t1_env_pkg::AOU_T1_S_MO_CNT),
      .RP0_M_RD_MO_CNT    (aou_t1_env_pkg::AOU_T1_M_MO_CNT),
      .RP0_M_WR_MO_CNT    (aou_t1_env_pkg::AOU_T1_M_MO_CNT),
      .RP1_S_RD_MO_CNT    (aou_t1_env_pkg::AOU_T1_S_MO_CNT),
      .RP1_S_WR_MO_CNT    (aou_t1_env_pkg::AOU_T1_S_MO_CNT),
      .RP1_M_RD_MO_CNT    (aou_t1_env_pkg::AOU_T1_M_MO_CNT),
      .RP1_M_WR_MO_CNT    (aou_t1_env_pkg::AOU_T1_M_MO_CNT),
      .RP2_S_RD_MO_CNT    (aou_t1_env_pkg::AOU_T1_S_MO_CNT),
      .RP2_S_WR_MO_CNT    (aou_t1_env_pkg::AOU_T1_S_MO_CNT),
      .RP2_M_RD_MO_CNT    (aou_t1_env_pkg::AOU_T1_M_MO_CNT),
      .RP2_M_WR_MO_CNT    (aou_t1_env_pkg::AOU_T1_M_MO_CNT),
      .RP3_S_RD_MO_CNT    (aou_t1_env_pkg::AOU_T1_S_MO_CNT),
      .RP3_S_WR_MO_CNT    (aou_t1_env_pkg::AOU_T1_S_MO_CNT),
      .RP3_M_RD_MO_CNT    (aou_t1_env_pkg::AOU_T1_M_MO_CNT),
      .RP3_M_WR_MO_CNT    (aou_t1_env_pkg::AOU_T1_M_MO_CNT)
`ifdef AOU_RX_FIFO_ALT
      ,
      .RP0_RX_AW_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[0][0]),
      .RP0_RX_AR_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[0][1]),
      .RP0_RX_W_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[0][2]),
      .RP0_RX_R_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[0][3]),
      .RP0_RX_B_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[0][4]),
      .RP1_RX_AW_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[1][0]),
      .RP1_RX_AR_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[1][1]),
      .RP1_RX_W_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[1][2]),
      .RP1_RX_R_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[1][3]),
      .RP1_RX_B_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[1][4]),
      .RP2_RX_AW_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[2][0]),
      .RP2_RX_AR_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[2][1]),
      .RP2_RX_W_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[2][2]),
      .RP2_RX_R_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[2][3]),
      .RP2_RX_B_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[2][4]),
      .RP3_RX_AW_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[3][0]),
      .RP3_RX_AR_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[3][1]),
      .RP3_RX_W_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[3][2]),
      .RP3_RX_R_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[3][3]),
      .RP3_RX_B_FIFO_DEPTH(aou_t1_env_pkg::AOU_T1_RX_DEPTH[3][4]),
      .RX_AW_FIFO_RS_EN(aou_t1_env_pkg::AOU_T1_RX_RS_EN),
      .RX_AR_FIFO_RS_EN(aou_t1_env_pkg::AOU_T1_RX_RS_EN),
      .RX_B_FIFO_RS_EN(aou_t1_env_pkg::AOU_T1_RX_RS_EN)
`endif
  ) u_dut (
      .I_CLK    (clk),
      .I_RESETN (rst_n),
      .I_PCLK   (pclk),
      .I_PRESETN(prst_n),

      .I_AOU_APB_SI0_PSEL   (apb.psel),
      .I_AOU_APB_SI0_PENABLE(apb.penable),
      .I_AOU_APB_SI0_PADDR  (apb.paddr),
      .I_AOU_APB_SI0_PWRITE (apb.pwrite),
      .I_AOU_APB_SI0_PWDATA (apb.pwdata),
      .O_AOU_APB_SI0_PRDATA (apb.prdata),
      .O_AOU_APB_SI0_PREADY (apb.pready),
      .O_AOU_APB_SI0_PSLVERR(apb.pslverr),

      .O_AOU_RX_AXI_M_ARID   (m_arid),    .O_AOU_RX_AXI_M_ARADDR (m_araddr),
      .O_AOU_RX_AXI_M_ARLEN  (m_arlen),   .O_AOU_RX_AXI_M_ARSIZE (m_arsize),
      .O_AOU_RX_AXI_M_ARBURST(m_arburst), .O_AOU_RX_AXI_M_ARLOCK (m_arlock),
      .O_AOU_RX_AXI_M_ARCACHE(m_arcache), .O_AOU_RX_AXI_M_ARPROT (m_arprot),
      .O_AOU_RX_AXI_M_ARQOS  (m_arqos),   .O_AOU_RX_AXI_M_ARUSER (m_aruser),
      .O_AOU_RX_AXI_M_ARVALID(m_arvalid),
      .I_AOU_RX_AXI_M_ARREADY(m_arready),
      .I_AOU_TX_AXI_M_RID    (m_rid),     .I_AOU_TX_AXI_M_RDATA  (m_rdata),
      .I_AOU_TX_AXI_M_RRESP  (m_rresp),   .I_AOU_TX_AXI_M_RLAST  (m_rlast),
      .I_AOU_TX_AXI_M_RUSER  (m_ruser),
      .I_AOU_TX_AXI_M_RVALID (m_rvalid),  .O_AOU_TX_AXI_M_RREADY (m_rready),
      .O_AOU_RX_AXI_M_AWID   (m_awid),    .O_AOU_RX_AXI_M_AWADDR (m_awaddr),
      .O_AOU_RX_AXI_M_AWLEN  (m_awlen),   .O_AOU_RX_AXI_M_AWSIZE (m_awsize),
      .O_AOU_RX_AXI_M_AWBURST(m_awburst), .O_AOU_RX_AXI_M_AWLOCK (m_awlock),
      .O_AOU_RX_AXI_M_AWCACHE(m_awcache), .O_AOU_RX_AXI_M_AWPROT (m_awprot),
      .O_AOU_RX_AXI_M_AWQOS  (m_awqos),   .O_AOU_RX_AXI_M_AWUSER (m_awuser),
      .O_AOU_RX_AXI_M_AWVALID(m_awvalid),
      .I_AOU_RX_AXI_M_AWREADY(m_awready),
      .O_AOU_RX_AXI_M_WDATA  (m_wdata),   .O_AOU_RX_AXI_M_WSTRB  (m_wstrb),
      .O_AOU_RX_AXI_M_WLAST  (m_wlast),   .O_AOU_RX_AXI_M_WUSER  (m_wuser),
      .O_AOU_RX_AXI_M_WVALID (m_wvalid),
      .I_AOU_RX_AXI_M_WREADY (m_wready),
      .I_AOU_TX_AXI_M_BID    (m_bid),     .I_AOU_TX_AXI_M_BRESP  (m_bresp),
      .I_AOU_TX_AXI_M_BUSER  (m_buser),
      .I_AOU_TX_AXI_M_BVALID (m_bvalid),  .O_AOU_TX_AXI_M_BREADY (m_bready),

      .I_AOU_TX_AXI_S_ARID   (s_arid),    .I_AOU_TX_AXI_S_ARADDR (s_araddr),
      .I_AOU_TX_AXI_S_ARLEN  (s_arlen),   .I_AOU_TX_AXI_S_ARSIZE (s_arsize),
      .I_AOU_TX_AXI_S_ARBURST(s_arburst), .I_AOU_TX_AXI_S_ARLOCK (s_arlock),
      .I_AOU_TX_AXI_S_ARCACHE(s_arcache), .I_AOU_TX_AXI_S_ARPROT (s_arprot),
      .I_AOU_TX_AXI_S_ARQOS  (s_arqos),   .I_AOU_TX_AXI_S_ARVALID(s_arvalid),
      .I_AOU_TX_AXI_S_ARUSER (s_aruser),
      .O_AOU_TX_AXI_S_ARREADY(s_arready),
      .O_AOU_RX_AXI_S_RID    (s_rid),     .O_AOU_RX_AXI_S_RDATA  (s_rdata),
      .O_AOU_RX_AXI_S_RRESP  (s_rresp),   .O_AOU_RX_AXI_S_RLAST  (s_rlast),
      .O_AOU_RX_AXI_S_RUSER  (s_ruser),
      .O_AOU_RX_AXI_S_RVALID (s_rvalid),  .I_AOU_RX_AXI_S_RREADY (s_rready),
      .I_AOU_TX_AXI_S_AWID   (s_awid),    .I_AOU_TX_AXI_S_AWADDR (s_awaddr),
      .I_AOU_TX_AXI_S_AWLEN  (s_awlen),   .I_AOU_TX_AXI_S_AWSIZE (s_awsize),
      .I_AOU_TX_AXI_S_AWBURST(s_awburst), .I_AOU_TX_AXI_S_AWLOCK (s_awlock),
      .I_AOU_TX_AXI_S_AWCACHE(s_awcache), .I_AOU_TX_AXI_S_AWPROT (s_awprot),
      .I_AOU_TX_AXI_S_AWQOS  (s_awqos),   .I_AOU_TX_AXI_S_AWVALID(s_awvalid),
      .I_AOU_TX_AXI_S_AWUSER (s_awuser),
      .O_AOU_TX_AXI_S_AWREADY(s_awready),
      .I_AOU_TX_AXI_S_WDATA  (s_wdata),   .I_AOU_TX_AXI_S_WSTRB  (s_wstrb),
      .I_AOU_TX_AXI_S_WLAST  (s_wlast),   .I_AOU_TX_AXI_S_WVALID (s_wvalid),
      .I_AOU_TX_AXI_S_WUSER  (s_wuser),
      .O_AOU_TX_AXI_S_WREADY (s_wready),
      .O_AOU_RX_AXI_S_BID    (s_bid),     .O_AOU_RX_AXI_S_BRESP  (s_bresp),
      .O_AOU_RX_AXI_S_BUSER  (s_buser),
      .O_AOU_RX_AXI_S_BVALID (s_bvalid),  .I_AOU_RX_AXI_S_BREADY (s_bready),

`ifdef TWO_PHY
      .I_PHY_TYPE            (fdi_brg.phy_type),
`endif
      .I_FDI_PL_0_VALID      (fdi_mb0.pl_valid),
      .I_FDI_PL_0_DATA       (fdi_mb0.pl_data[WD0-1:0]),
      .I_FDI_PL_0_FLIT_CANCEL(fdi_mb0.pl_flit_cancel),
      .I_FDI_PL_0_TRDY       (fdi_mb0.pl_trdy),
      .I_FDI_PL_0_STALLREQ   (fdi_mb0.pl_stallreq),
      .I_FDI_PL_0_STATE_STS  (fdi_mb0.pl_state_sts),
      .O_FDI_LP_0_DATA       (lp0_data),
      .O_FDI_LP_0_VALID      (fdi_mb0.lp_valid),
      .O_FDI_LP_0_IRDY       (fdi_mb0.lp_irdy),
      .O_FDI_LP_0_STALLACK   (fdi_mb0.lp_stallack),
`ifdef TWO_PHY
      .I_FDI_PL_1_VALID      (fdi_mb1.pl_valid),
      .I_FDI_PL_1_DATA       (fdi_mb1.pl_data[WD1-1:0]),
      .I_FDI_PL_1_FLIT_CANCEL(fdi_mb1.pl_flit_cancel),
      .I_FDI_PL_1_TRDY       (fdi_mb1.pl_trdy),
      .I_FDI_PL_1_STALLREQ   (fdi_mb1.pl_stallreq),
      .I_FDI_PL_1_STATE_STS  (fdi_mb1.pl_state_sts),
      .O_FDI_LP_1_DATA       (lp1_data),
      .O_FDI_LP_1_VALID      (fdi_mb1.lp_valid),
      .O_FDI_LP_1_IRDY       (fdi_mb1.lp_irdy),
      .O_FDI_LP_1_STALLACK   (fdi_mb1.lp_stallack),
`endif

      .I_PL_INBAND_PRES      (fdi_lsm.pl_inband_pres),
      .I_PL_CLK_REQ          (fdi_lsm.pl_clk_req),
      .I_PL_WAKE_ACK         (fdi_lsm.pl_wake_ack),
      .I_PL_RX_ACTIVE_REQ    (fdi_lsm.pl_rx_active_req),
      .O_LP_STATE_REQ        (fdi_lsm.lp_state_req),
      .O_LP_WAKE_REQ         (fdi_lsm.lp_wake_req),
      .O_LP_CLK_ACK          (fdi_lsm.lp_clk_ack),
      .O_LP_RX_ACTIVE_STS    (fdi_lsm.lp_rx_active_sts),
      .O_LP_LINKERROR        (fdi_lsm.lp_linkerror),

      .I_SW_ACTIVATE_START   (fdi_brg.sw_activate_start),
      .I_SW_LINKERROR_INJECT (fdi_brg.sw_linkerror_inject),
      .O_FDI_FSM_STATE       (fdi_brg.fdi_fsm_state),
      .O_FDI_LINK_UP         (fdi_brg.fdi_link_up),

      .INT_REQ_LINKRESET     (status.req_linkreset),
      .INT_SI0_ID_MISMATCH   (status.int_si0_id_mismatch),
      .INT_MI0_ID_MISMATCH   (status.int_mi0_id_mismatch),
      .INT_EARLY_RESP_ERR    (status.int_early_resp_err),
      .INT_EARLY_WDT_ERR     (status.int_early_wdt_err),
      .INT_ACTIVATE_START    (status.int_activate_start),
      .INT_DEACTIVATE_START  (status.int_deactivate_start),
      .INT_FDI_LINK_DOWN     (status.int_fdi_link_down),

      .TIEL_DFT_MODESCAN        (rst.dft_modescan)
  );

  // ---------------------------------------------------------------------------
  // AOU_FDI_CHECKER, one per PHY at that PHY's width (aou_fdi_chk_phy). A new
  // observed-link epoch starts whenever the Adapter reports Reset (both
  // encodings use 0). A two-PHY build carries the link on the PHY I_PHY_TYPE
  // selects, fixed for the test: the other PHY's instance is held in link
  // reset, and fdi_chk shows the adapter the selected one's reports.
  // ---------------------------------------------------------------------------
`ifndef TWO_PHY
  if (WD0 <= 1024) begin : g_fdi_chk
    aou_fdi_chk_phy #(.WD(WD0), .RP_COUNT(RP_COUNT)) u_fdi_chk0 (
        .clk            (clk),
        .rst_n          (rst_n),
        .link_reset     (fdi_mb0.pl_state_sts == 4'h0),
        .lp_valid       (fdi_mb0.lp_valid),
        .lp_irdy        (fdi_mb0.lp_irdy),
        .lp_data        (lp0_data),
        .pl_trdy        (fdi_mb0.pl_trdy),
        .pl_active      (ucie_fdi_pkg::fdi_sts_active(fdi_mb0.pl_state_sts)),
        .pl_valid       (fdi_mb0.pl_valid),
        .pl_data        (fdi_mb0.pl_data[WD0-1:0]),
        .pl_flit_cancel (fdi_mb0.pl_flit_cancel),
        .act_st_disabled(status.activate_st_disabled),
        .act_st_enabled (status.activate_st_enabled),
        .err_clear      (fdi_chk.err_clear),
        .chk            (fdi_chk)
    );
  end else begin : g_no_fdi_chk
    // AOU_FDI_CHECKER supports 32/64/128 B beats only; a 256 B build has no
    // checker (aou_t1_env_cfg.fdi_chk_en is off) and the interface idles.
    assign fdi_chk.rst_n               = rst_n;
    assign fdi_chk.violation           = '0;
    assign fdi_chk.trigger             = 1'b0;
    assign fdi_chk.viol_cnt            = '0;
    assign fdi_chk.capture_valid       = 1'b0;
    assign fdi_chk.capture_code        = '0;
    assign fdi_chk.capture_dir         = 1'b0;
    assign fdi_chk.capture_flit_seq    = '0;
    assign fdi_chk.capture_granule_idx = '0;
    assign fdi_chk.capture_granule     = '0;
    assign fdi_chk.check_enabled       = '0;
    assign fdi_chk.lp_flit_seq         = '0;
    assign fdi_chk.pl_flit_seq         = '0;
    assign fdi_chk.xchk_violation      = '0;
    assign fdi_chk.dir_violation       = '0;
    assign fdi_chk.dir_flit_seq        = '0;
    assign fdi_chk.late_adv            = '0;
  end
`else
  aou_fdi_checker_if fdi_chk_p0 (.clk(clk));
  aou_fdi_checker_if fdi_chk_p1 (.clk(clk));
  // Before the LSM driver sets I_PHY_TYPE it is X; PHY 0 is watched until then.
  wire chk_sel1 = (fdi_brg.phy_type === 1'b1);

  aou_fdi_chk_phy #(.WD(WD0), .RP_COUNT(RP_COUNT)) u_fdi_chk0 (
      .clk            (clk),
      .rst_n          (rst_n),
      .link_reset     (fdi_mb0.pl_state_sts == 4'h0 || chk_sel1),
      .lp_valid       (fdi_mb0.lp_valid),
      .lp_irdy        (fdi_mb0.lp_irdy),
      .lp_data        (lp0_data),
      .pl_trdy        (fdi_mb0.pl_trdy),
      .pl_active      (ucie_fdi_pkg::fdi_sts_active(fdi_mb0.pl_state_sts)),
      .pl_valid       (fdi_mb0.pl_valid),
      .pl_data        (fdi_mb0.pl_data[WD0-1:0]),
      .pl_flit_cancel (fdi_mb0.pl_flit_cancel),
      .act_st_disabled(status.activate_st_disabled),
      .act_st_enabled (status.activate_st_enabled),
      .err_clear      (fdi_chk.err_clear),
      .chk            (fdi_chk_p0)
  );

  aou_fdi_chk_phy #(.WD(WD1), .RP_COUNT(RP_COUNT)) u_fdi_chk1 (
      .clk            (clk),
      .rst_n          (rst_n),
      .link_reset     (fdi_mb1.pl_state_sts == 4'h0 || !chk_sel1),
      .lp_valid       (fdi_mb1.lp_valid),
      .lp_irdy        (fdi_mb1.lp_irdy),
      .lp_data        (lp1_data),
      .pl_trdy        (fdi_mb1.pl_trdy),
      .pl_active      (ucie_fdi_pkg::fdi_sts_active(fdi_mb1.pl_state_sts)),
      .pl_valid       (fdi_mb1.pl_valid),
      .pl_data        (fdi_mb1.pl_data[WD1-1:0]),
      .pl_flit_cancel (fdi_mb1.pl_flit_cancel),
      .act_st_disabled(status.activate_st_disabled),
      .act_st_enabled (status.activate_st_enabled),
      .err_clear      (fdi_chk.err_clear),
      .chk            (fdi_chk_p1)
  );

  assign fdi_chk.rst_n = rst_n;
  always_comb begin
    if (chk_sel1) begin
      fdi_chk.violation           = fdi_chk_p1.violation;
      fdi_chk.trigger             = fdi_chk_p1.trigger;
      fdi_chk.viol_cnt            = fdi_chk_p1.viol_cnt;
      fdi_chk.capture_valid       = fdi_chk_p1.capture_valid;
      fdi_chk.capture_code        = fdi_chk_p1.capture_code;
      fdi_chk.capture_dir         = fdi_chk_p1.capture_dir;
      fdi_chk.capture_flit_seq    = fdi_chk_p1.capture_flit_seq;
      fdi_chk.capture_granule_idx = fdi_chk_p1.capture_granule_idx;
      fdi_chk.capture_granule     = fdi_chk_p1.capture_granule;
      fdi_chk.check_enabled       = fdi_chk_p1.check_enabled;
      fdi_chk.lp_flit_seq         = fdi_chk_p1.lp_flit_seq;
      fdi_chk.pl_flit_seq         = fdi_chk_p1.pl_flit_seq;
      fdi_chk.xchk_violation      = fdi_chk_p1.xchk_violation;
      fdi_chk.dir_violation       = fdi_chk_p1.dir_violation;
      fdi_chk.dir_flit_seq        = fdi_chk_p1.dir_flit_seq;
      fdi_chk.late_adv            = fdi_chk_p1.late_adv;
    end else begin
      fdi_chk.violation           = fdi_chk_p0.violation;
      fdi_chk.trigger             = fdi_chk_p0.trigger;
      fdi_chk.viol_cnt            = fdi_chk_p0.viol_cnt;
      fdi_chk.capture_valid       = fdi_chk_p0.capture_valid;
      fdi_chk.capture_code        = fdi_chk_p0.capture_code;
      fdi_chk.capture_dir         = fdi_chk_p0.capture_dir;
      fdi_chk.capture_flit_seq    = fdi_chk_p0.capture_flit_seq;
      fdi_chk.capture_granule_idx = fdi_chk_p0.capture_granule_idx;
      fdi_chk.capture_granule     = fdi_chk_p0.capture_granule;
      fdi_chk.check_enabled       = fdi_chk_p0.check_enabled;
      fdi_chk.lp_flit_seq         = fdi_chk_p0.lp_flit_seq;
      fdi_chk.pl_flit_seq         = fdi_chk_p0.pl_flit_seq;
      fdi_chk.xchk_violation      = fdi_chk_p0.xchk_violation;
      fdi_chk.dir_violation       = fdi_chk_p0.dir_violation;
      fdi_chk.dir_flit_seq        = fdi_chk_p0.dir_flit_seq;
      fdi_chk.late_adv            = fdi_chk_p0.late_adv;
    end
  end
`endif

`ifdef UVM
  // ---------------------------------------------------------------------------
  // SV-UVM harness: the test classes (module scope, after aou_seq_lib_pkg),
  // uvm_config_db publication of every interface instance, run_test().
  // ---------------------------------------------------------------------------
  import ocah_lib_pkg::*;
  import aou_rule_pkg::*;
  import aou_axi_pkg::*;
  import ucie_fdi_pkg::*;
  import ucie_lsm_pkg::*;
  import aou_fdi_layer_pkg::*;
  import aou_l3_pkg::*;
  import aou_reg_pkg::*;
  import aou_core_csr_uvm_pkg::*;
  import aou_t1_env_pkg::*;
  import aou_seq_lib_pkg::*;
  import aou_fdi_test_pkg::*;

  `include "aou_tests.sv"

  for (genvar r = 0; r < RP_COUNT; r++) begin : g_axi_cfg
    initial begin
      uvm_config_db #(aou_axi_vif_t)::set(null, "*", $sformatf("s_axi%0d", r), s_axi[r]);
      uvm_config_db #(aou_axi_vif_t)::set(null, "*", $sformatf("m_axi%0d", r), m_axi[r]);
    end
  end

  initial begin
    uvm_config_db #(virtual ucie_fdi_mb_if #(.DATA_W(BUS_W)))::set(null, "*", "fdi_mb0", fdi_mb0);
`ifdef TWO_PHY
    uvm_config_db #(virtual ucie_fdi_mb_if #(.DATA_W(BUS_W)))::set(null, "*", "fdi_mb1", fdi_mb1);
`endif
    uvm_config_db #(virtual ucie_fdi_lsm_if)::set(null, "*", "fdi_lsm", fdi_lsm);
    uvm_config_db #(virtual aou_bringup_if)::set(null, "*", "aou_bringup", fdi_brg);
    uvm_config_db #(virtual aou_apb_if #(.ADDR_W(32), .DATA_W(32)))::set(null, "*", "apb", apb);
    uvm_config_db #(virtual aou_status_if)::set(null, "*", "status", status);
    uvm_config_db #(virtual aou_irq_if)::set(null, "*", "irq", irq);
    uvm_config_db #(virtual aou_wdt_if)::set(null, "*", "wdt", wdt);
    uvm_config_db #(virtual aou_rx_gs_if)::set(null, "*", "gs", gs);
    uvm_config_db #(virtual aou_tx_lane_if)::set(null, "*", "tx_lane", tx_lane);
    uvm_config_db #(virtual aou_rst_if)::set(null, "*", "rst", rst);
    uvm_config_db #(virtual aou_axi4pc_ctl_if)::set(null, "*", "axi4pc_ctl", axi4pc_ctl);
    uvm_config_db #(virtual aou_fdi_checker_if)::set(null, "*", "fdi_chk", fdi_chk);
    run_test();
  end
`endif

  // fc.json for scripts/fc_report.py, when the run passes +aou_fc_json (make run COV=1).
  final aou_fc_pkg::aou_fc_db::write_requested();

`ifdef AOU_AXI4PC
  // ---------------------------------------------------------------------------
  // Arm Axi4PC (BP063, optional; Makefile AXI4PC) on each RP's DUT S and M ports, at
  // the RP's own width (g_rp). tb/aou_axi4pc_msg.svh reports its failures as UVM
  // errors. AoU has no REGION signals and no low-power interface; the five USER
  // signals are 16 bits wide (AoU v0.8 Table 31).
  // The bench stalls READY on purpose, so the recommended MAX_WAIT rules are off.
  // ARESETn comes from tb/aou_axi4pc_gate.sv: the port's reset (axi_port_rst_n),
  // held after a reset only the DUT saw, after a link event, and on one port a test has
  // given up on until its reset (aou_t1_axi4pc_ctl).
  // ---------------------------------------------------------------------------
`define AOU_AXI4PC_PORT(P) \
    aou_axi4pc_gate u_``P``_gate ( \
      .clk(clk), .bus_rst_n(rst_n), .port_rst_n(axi_port_rst_n), \
      .off_set(axi4pc_ctl.off_set | axi4pc_ctl.P``_hold[r]), \
      .resync(axi4pc_ctl.P``_resync[r]), \
      .awvalid(P``_awvalid[r]), .awready(P``_awready[r]), .wvalid(P``_wvalid[r]), \
      .wready(P``_wready[r]), .wlast(P``_wlast[r]), .bvalid(P``_bvalid[r]), \
      .bready(P``_bready[r]), .arvalid(P``_arvalid[r]), .arready(P``_arready[r]), \
      .rvalid(P``_rvalid[r]), .rready(P``_rready[r]), .rlast(P``_rlast[r]), \
      .chk_rst_n(P``_chk_rst_n), .off(axi4pc_ctl.P``_off[r]), \
      .sync_wait(axi4pc_ctl.P``_sync_wait[r]) \
    ); \
    Axi4PC #( \
      .DATA_WIDTH(rp_w(r)), .WID_WIDTH(10), .RID_WIDTH(10), .ADDR_WIDTH(64), \
      .AWUSER_WIDTH(16), .WUSER_WIDTH(16), .BUSER_WIDTH(16), .ARUSER_WIDTH(16), .RUSER_WIDTH(16), \
      .MAXRBURSTS(`AOU_AXI4PC_MAXBURSTS), .MAXWBURSTS(`AOU_AXI4PC_MAXBURSTS), \
      .RecMaxWaitOn(1'b0) \
    ) u_``P``_axi4pc ( \
      .ACLK(clk), .ARESETn(P``_chk_rst_n), \
      .AWID(P``_awid[r]), .AWADDR(P``_awaddr[r]), .AWLEN(P``_awlen[r]), \
      .AWSIZE(P``_awsize[r]), .AWBURST(P``_awburst[r]), .AWLOCK(P``_awlock[r]), \
      .AWCACHE(P``_awcache[r]), .AWPROT(P``_awprot[r]), .AWQOS(P``_awqos[r]), \
      .AWREGION(4'b0), .AWUSER(P``_awuser[r]), .AWVALID(P``_awvalid[r]), .AWREADY(P``_awready[r]), \
      .WLAST(P``_wlast[r]), .WDATA(P``_wdata[r][rp_w(r)-1:0]), .WSTRB(P``_wstrb[r][rp_w(r)/8-1:0]), .WUSER(P``_wuser[r]), \
      .WVALID(P``_wvalid[r]), .WREADY(P``_wready[r]), \
      .BID(P``_bid[r]), .BRESP(P``_bresp[r]), .BUSER(P``_buser[r]), \
      .BVALID(P``_bvalid[r]), .BREADY(P``_bready[r]), \
      .ARID(P``_arid[r]), .ARADDR(P``_araddr[r]), .ARLEN(P``_arlen[r]), \
      .ARSIZE(P``_arsize[r]), .ARBURST(P``_arburst[r]), .ARLOCK(P``_arlock[r]), \
      .ARCACHE(P``_arcache[r]), .ARPROT(P``_arprot[r]), .ARQOS(P``_arqos[r]), \
      .ARREGION(4'b0), .ARUSER(P``_aruser[r]), .ARVALID(P``_arvalid[r]), .ARREADY(P``_arready[r]), \
      .RID(P``_rid[r]), .RLAST(P``_rlast[r]), .RDATA(P``_rdata[r][rp_w(r)-1:0]), .RRESP(P``_rresp[r]), \
      .RUSER(P``_ruser[r]), .RVALID(P``_rvalid[r]), .RREADY(P``_rready[r]), \
      .CACTIVE(1'b1), .CSYSREQ(1'b1), .CSYSACK(1'b1) \
    );
  for (genvar r = 0; r < RP_COUNT; r++) begin : g_axi4pc
    logic s_chk_rst_n;
    logic m_chk_rst_n;
    `AOU_AXI4PC_PORT(s)
    `AOU_AXI4PC_PORT(m)
  end
  for (genvar r = RP_COUNT; r < 8; r++) begin : g_axi4pc_none
    assign axi4pc_ctl.s_off[r] = 1'b0;
    assign axi4pc_ctl.m_off[r] = 1'b0;
    assign axi4pc_ctl.s_sync_wait[r] = 1'b0;
    assign axi4pc_ctl.m_sync_wait[r] = 1'b0;
  end
  assign axi4pc_ctl.present = 1'b1;
`undef AOU_AXI4PC_PORT
`else
  assign axi4pc_ctl.present = 1'b0;
  assign axi4pc_ctl.s_off = '0;
  assign axi4pc_ctl.m_off = '0;
  assign axi4pc_ctl.s_sync_wait = '0;
  assign axi4pc_ctl.m_sync_wait = '0;
`endif

endmodule : tb_top
