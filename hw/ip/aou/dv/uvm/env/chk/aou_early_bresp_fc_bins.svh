// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins table of aou_early_bresp_chk's covergroup (aou_fc_macros.svh): how each
// remote error of a write answered early was first shown reported (MAS 3.7.3),
// once per error: by a rise of INT_EARLY_RESP_ERR that only its RP could
// cause, or by a read of its RP's WRITE_EARLY_RESPONSE with WRITE_RESP_ERR set.
`define AOU_EARLY_BRESP_FC_PROOF(B) `B``_BIN(pin, 0, 0) `B``_BIN(read, 1, 1)
