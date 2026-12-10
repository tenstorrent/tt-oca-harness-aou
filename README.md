<!-- markdownlint-disable MD033 -- HTML is required for the centered logo and badges -->
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="DOC/assets/oca_white.svg">
    <img alt="Open Chiplet Atlas" src="DOC/assets/oca_black.svg" width="360">
  </picture>
</p>

<h1 align="center">AOU-RTL: AXI-over-UCIe Bridge IP</h1>

<p align="center">
  <a href="https://github.com/tenstorrent/tt-oca-harness-aou/actions/workflows/uvm-smoke.yml"><img alt="UVM Smoke CI" src="https://img.shields.io/github/actions/workflow/status/tenstorrent/tt-oca-harness-aou/uvm-smoke.yml?branch=main&label=uvm%20smoke"></a>
  <a href="LICENSE"><img alt="License: Apache-2.0" src="https://img.shields.io/badge/license-Apache--2.0-blue.svg"></a>
  <a href="DOC/MAS/index.adoc"><img alt="Documentation" src="https://img.shields.io/badge/docs-micro--architecture%20spec-brightgreen.svg"></a>
</p>
<!-- markdownlint-enable MD033 -->

Open-source RTL implementation of the AXI-over-UCIe (AoU) protocol [[1]](#references), bridging AXI4 traffic [[3]](#references) over the Universal Chiplet Interconnect Express (UCIe) 3.0 Flit-Die Interface (FDI) [[2]](#references). This bridge enables native AXI transactions to traverse UCIe die-to-die interconnects, facilitating high-performance communication between heterogeneous chiplets in multi-die systems—such as CPUs, GPUs, AI accelerators, and custom IP blocks—without requiring protocol conversion through PCIe or CXL.

Two top-level integration options are provided: `AOU_TOP` is a turn-key wrapper that includes an FDI bringup controller (`AOU_FDI_BRINGUP_CTRL`) for systems that want a self-contained UCIe FDI state machine, and `AOU_CORE_TOP` exposes the protocol engine directly for systems that already own the FDI bringup flow externally. Both top modules expose AXI4 master and slave interfaces, an APB3 configuration port [[4]](#references), and a parameterized FDI data plane: 32 B / 64 B / 128 B / 256 B single-PHY FDI interfaces, plus 32 B + 64 B and 64 B + 128 B two-PHY interfaces, selected via the `FDI_CONFIG` parameter for integration into UCIe-based chiplet designs. The AXI USER signals of every channel are carried as the AoU FLEX field in both directions (AoU v0.8 Basic Profile), and the Activation handshake exchanges the v0.8 per-RP profile fields. Error and status interrupts (link reset, slave/master errors, early-response errors and a per-RP write-transaction watchdog) are brought out as dedicated pins, each gated by the `AOU_INTERRUPT_MASK` register.

## Project Status

This is a **pre-release** design and should be considered **evaluation quality** until a 1.0 release is published. Interfaces, parameters, register layout, and internal architecture may change without notice between pre-1.0 revisions. The design has not yet completed full verification closure. Integrators are encouraged to evaluate, prototype, and provide feedback, but should not assume API or bit-level stability until the 1.0 release.

## Directory Structure

```
RTL/                    Design source (SystemVerilog / Verilog)
  LIB/                  Behavioral library cells (see Integration section)
  AXI4MUX_3X1/          AXI 3:1 mux / splitter / aggregator
csr/                    SystemRDL register definitions
DOC/                    Documentation
  integration_guide/    AOU_TOP / AOU_CORE_TOP integration guide
  MAS/                  AOU_CORE micro-architecture specification
  csr/                  Generated register docs (Markdown, HTML, C header)
INTEG/                  Integration collateral
  constraints/          SDC timing constraints and UPF power intent
  ipxact/               IP-XACT register map
hw/ip/aou/dv/           Verification: the SystemVerilog UVM testbench (tt-oca-dv layout)
scripts/                Collateral generation and validation scripts
```

## Getting Started

The fastest way to explore this IP:

1. **Clone and setup environment** (Python 3.12 or later):
   ```bash
   git clone https://github.com/tenstorrent/tt-oca-harness-aou.git
   cd tt-oca-harness-aou
   python3 -m venv venv
   source venv/bin/activate
   pip install -r requirements.txt
   ```

2. **Generate documentation and integration collateral:**
   ```bash
   bash scripts/gen_collateral.sh
   ```

3. **Review the interactive register browser:**
   Open `DOC/csr/html/index.html` in your browser to explore the register map.

4. **Run verification** (the UVM testbench; see [Running Verification](#running-verification)):
   ```bash
   cd hw/ip/aou/dv
   make setup && make test
   ```

See sections below for detailed documentation, integration guidance, and tool requirements.

## Documentation

- **[Integration Guide](DOC/integration_guide/integrator.adoc)** -- comprehensive guide for `AOU_TOP` and `AOU_CORE_TOP` covering module interfaces, parameter list (including `FDI_CONFIG`), register map, activation flow, debugging, verification, timing constraints, power intent, and library cell replacement.
- **[Micro-Architecture Specification](DOC/MAS/index.adoc)** -- AOU_CORE block-level architectural specification (datapaths, FIFO sizing, credit management, area, internal flows).
- **[CSR Documentation](DOC/csr/README.md)** -- register map outputs (Markdown, C header, interactive HTML browser, IP-XACT, UVM model).
- **Interactive HTML Register Browser** -- generated in `DOC/csr/html/` (see Tool Requirements below to generate).

## Tool Requirements

A Python virtual environment (Python 3.12 or later) is needed for register-map and documentation tooling (PeakRDL):

```bash
python3 -m venv venv
source venv/bin/activate
pip install -r requirements.txt
```

After setup, regenerate all IP integration collateral (register docs, IP-XACT, C header, HTML, UVM model):

```bash
bash scripts/gen_collateral.sh
```

## Running Verification

The verification environment for this IP is the VIP-free SystemVerilog/UVM
testbench in [`hw/ip/aou/dv/`](hw/ip/aou/dv/README.md). It drives `AOU_TOP` from
layered models of the remote die and the UCIe adapter, with spec-traced checkers,
a test plan, and code and functional coverage. It runs on
Synopsys VCS (the development simulator) and on Verilator, and needs no
commercial verification IP. A test that fails on a known DUT bug stays a failure
and cites its GitHub issue; only the older expected-failure entries for issues
#127 and #131 still grade their runs XFAIL, until those fixes merge. Start with [`hw/ip/aou/dv/README.md`](hw/ip/aou/dv/README.md);
the testbench architecture, the verification plan and the functional coverage
plan are [`hw/ip/aou/dv/docs/AOU_TB_ARCH.adoc`](hw/ip/aou/dv/docs/AOU_TB_ARCH.adoc),
[`hw/ip/aou/dv/docs/AOU_VPLAN.adoc`](hw/ip/aou/dv/docs/AOU_VPLAN.adoc) and
[`hw/ip/aou/dv/docs/AOU_FCOV.adoc`](hw/ip/aou/dv/docs/AOU_FCOV.adoc), and
[`hw/ip/aou/dv/docs/DECISIONS.md`](hw/ip/aou/dv/docs/DECISIONS.md) explains why it is
built the way it is. The bench follows the
[tt-oca-harness](https://github.com/tenstorrent/tt-oca-harness) DV layout and
conventions; it is complete and self-sufficient here, and running it through
that harness's runner is a separate, later step.

```bash
cd hw/ip/aou/dv
make setup               # once: fetch uvm-core and the Python tools (needs Python 3.12 or later)
make test                # build and run the default T1 test (VCS when available)
make test SIM=verilator  # the same on Verilator
```

The GitHub check-in workflow (`.github/workflows/uvm-smoke.yml`) builds the
testbench on Verilator and runs one seed of each scenario of its `ci` group (one
cheap scenario for each behaviour, from every area) on the default build and on two
multi-RP builds; the full regression runs on VCS.

## Integration

For integrators bringing AOU_TOP or AOU_CORE_TOP into a chip design:

- **[Integration Guide, Section 8](DOC/integration_guide/integrator.adoc#aou-ig-ip-integration-collateral)** covers all integration collateral: generated outputs, timing constraints (SDC), power intent (UPF), and library cell replacement guidance.
- **Timing constraints**: `INTEG/constraints/aou_core_top.sdc` (1 GHz core, 100 MHz APB).
- **Power intent**: `INTEG/constraints/aou_core_top.upf` (single always-on domain).
- **Library cells** in `RTL/LIB/` are behavioral reference models that must be replaced with process-appropriate implementations before synthesis. See [integration guide Section 8.7](DOC/integration_guide/integrator.adoc#aou-ig-library-cell-replacement) for details.

## License

This project originated from a collaboration between BOS Semiconductors and Tenstorrent USA, Inc.:

- **Code**: Licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE) for the full license text.
- **Documentation and images**: All documentation, images, and generated HTML content in the DOC/ directory are licensed under Creative Commons Attribution 4.0 International (CC-BY). See [LICENSE-DOCS](LICENSE-DOCS).
- **Copyright holders**: See [COPYRIGHT](COPYRIGHT) for detailed copyright information.
- **Third-party attributions**: See [NOTICE](NOTICE) for required notices and attributions.

## Contributing

We welcome contributions from the community! Here's how you can help:

- **Report bugs**: Submit issues via [GitHub Issues](https://github.com/tenstorrent/tt-oca-harness-aou/issues)
- **Submit changes**: Create pull requests for bug fixes and new features
- **Review process**: Pull requests are reviewed on a weekly basis

Please see [CONTRIBUTING.md](CONTRIBUTING.md) for detailed guidelines on how to contribute, including coding standards, testing requirements, and commit message format.

All contributors are expected to adhere to our [Code of Conduct](CODE_OF_CONDUCT.md).

For security vulnerabilities, please see our [Security Policy](SECURITY.md) for responsible disclosure procedures.

## References

1. **AXI over UCIe (AoU) Protocol Specification, v0.7 and v0.8**
   *Access through Open Chiplet Atlas. This specification defines the native mapping of AMBA AXI transactions over UCIe die-to-die interconnects. The design follows v0.7, with the v0.8 FLEX field (AXI USER) and Activation profile exchange; see the Micro-Architecture Specification, Section 1.1.*
   Contact: [Open Chiplet Atlas](https://openchipletatlas.org)

2. **Universal Chiplet Interconnect Express (UCIe) Specification, Revision 3.0**
   *Available through the UCIe Consortium.*
   Download: [UCIe Consortium Specifications](https://www.uciexpress.org/specifications)

3. **Arm AMBA AXI and ACE Protocol Specification (AXI4)**
   *Official Arm specification for the Advanced eXtensible Interface protocol.*
   Download: [Arm Developer Documentation](https://developer.arm.com/documentation/ihi0022)

4. **Arm AMBA APB Protocol Specification**
   *Official Arm specification for the Advanced Peripheral Bus protocol.*
   Download: [Arm Developer Documentation](https://developer.arm.com/documentation/ihi0024)

---

## Third-Party Trademarks

Arm, AMBA, AXI, APB, and ACE are registered trademarks or trademarks of Arm Limited (or its subsidiaries) in the US and/or elsewhere.

Universal Chiplet Interconnect Express (UCIe) is a trademark of the UCIe Consortium.

All other trademarks are the property of their respective owners.
