// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Bins table of aou_pattern_seq (aou_fc_macros.svh): seq.walk_cg, once per
// manager whose walking 1 or walking 0 has been written through every bit of
// its port's full beat and read back.
`define AOU_PATTERN_FC_WALK(B) `B``_BIN(walk1_full, 0, 0) `B``_BIN(walk0_full, 1, 1)
