// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Tells the scoreboard which local writes the DUT answers with an early write
// response (MAS 3.7; aou_scoreboard::early). Such a write gets OKAY on B even
// where the remote memory answers it with an error: the DUT reports that error
// by interrupt and register capture instead (MAS 3.7.3), which the early
// response checker predicts. The scoreboard asks once per completed local
// write whose remote region gives an error.
interface class aou_sb_early_resp;
  pure virtual function bit answered_early(aou_axi_txn t);
endclass
