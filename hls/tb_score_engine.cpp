// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// tb_score_engine.cpp
//
// HLS C-sim testbench. Reads score_test_vectors.csv produced by
// python/generate_score_test_vectors.py and checks each row against
// congestion_score_engine(). Returns 0 on PASS, nonzero on FAIL.
// -----------------------------------------------------------------------------

#include "score_engine.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>

int main() {
    const char* path = std::getenv("SCORE_VECTORS");
    if (!path) path = "../score_test_vectors.csv";

    FILE* f = std::fopen(path, "r");
    if (!f) {
        std::fprintf(stderr, "cannot open %s\n", path);
        return 1;
    }

    char line[256];
    if (!std::fgets(line, sizeof(line), f)) {
        std::fprintf(stderr, "empty file\n");
        std::fclose(f);
        return 1;
    }

    int total = 0;
    int fails = 0;
    while (std::fgets(line, sizeof(line), f)) {
        int bn, pn, qd, ef, bf, ia, wb, wp, wq, we, wbs, wi, expected;
        int rc = std::sscanf(line, "%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d",
                              &bn, &pn, &qd, &ef, &bf, &ia,
                              &wb, &wp, &wq, &we, &wbs, &wi,
                              &expected);
        if (rc < 13) continue;
        ap_uint<8> got;
        congestion_score_engine(
            bn, pn, qd, ef, bf, ia,
            wb, wp, wq, we, wbs, wi,
            got
        );
        if ((int)got != expected) {
            fails++;
            if (fails <= 5) {
                std::fprintf(stderr,
                    "mismatch row=%d expected=%d got=%d\n", total, expected, (int)got);
            }
        }
        total++;
    }
    std::fclose(f);

    std::printf("tb_score_engine: %d/%d PASS\n", total - fails, total);
    return (fails == 0) ? 0 : 1;
}
