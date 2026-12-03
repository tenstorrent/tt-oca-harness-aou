// SPDX-License-Identifier: Apache-2.0
// SPDX-FileCopyrightText: © 2026 Tenstorrent USA Inc

// Tells the scoreboard which local reads' data it cannot compare with its
// golden copy (aou_scoreboard::rd_filter). The scoreboard asks once per
// completed local read, before checking it; the response codes, the beat count
// and the end-of-test memory comparison are checked whatever the answer.
interface class aou_sb_rd_filter;
  pure virtual function bit rd_data_unchecked(aou_axi_txn t);
endclass
