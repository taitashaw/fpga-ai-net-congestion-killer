// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// tb_toeplitz_vs_golden
//
// Unit test for flow_hash_engine. Reads 1000 Python-generated
// (5-tuple, expected_hash) vectors from toeplitz_vectors.sv_in and
// compares against the RTL hash. Captures observed hashes into a
// queue and compares end-to-end at finish (avoids edge-sampling
// races between the driver and the compare always-block).
// -----------------------------------------------------------------------------

`timescale 1ns / 1ps
`include "packet_metadata_pkg.sv"

module tb_toeplitz_vs_golden;
  import packet_metadata_pkg::*;

  logic aclk = 1'b0;
  initial forever #1.25 aclk = ~aclk;
  logic aresetn = 1'b0;
  initial begin
    #50 aresetn = 1'b1;
  end

  parsed_meta_t parsed_meta;
  logic         parsed_meta_valid;
  logic [HASH_W-1:0] hash_out;
  logic              hash_valid;

  flow_hash_engine dut (
    .aclk_data         (aclk),
    .aresetn_data      (aresetn),
    .parsed_meta       (parsed_meta),
    .parsed_meta_valid (parsed_meta_valid),
    .toeplitz_key      (RSS_STANDARD_KEY),
    .hash_out          (hash_out),
    .bucket_idx        (),
    .way_pref          (),
    .tag               (),
    .hash_valid        (hash_valid),
    .parsed_meta_dly   ()
  );

  logic [31:0] expected_hash_q [$];
  logic [31:0] observed_hash_q [$];

  // Capture observed hashes when valid.
  always_ff @(posedge aclk) begin
    if (aresetn && hash_valid) begin
      observed_hash_q.push_back(hash_out);
    end
  end

  initial begin
    int fd;
    int rc;
    int src_u, dst_u, sp_int, dp_int, pr_int, eh_int;
    int total = 0;
    int fails = 0;

    parsed_meta       = '0;
    parsed_meta_valid = 1'b0;

    @(posedge aresetn);
    repeat (10) @(posedge aclk);

    fd = $fopen("toeplitz_vectors.sv_in", "r");
    if (fd == 0) begin
      $display("tb_toeplitz_vs_golden: FAIL (cannot open vectors file)");
      $finish;
    end

    while (!$feof(fd)) begin
      rc = $fscanf(fd, "%d %d %d %d %d %d", src_u, dst_u, sp_int, dp_int, pr_int, eh_int);
      if (rc < 6) break;

      @(posedge aclk);
      parsed_meta              <= '0;
      parsed_meta.valid        <= 1'b1;
      parsed_meta.is_tcp_or_udp <= 1'b1;
      parsed_meta.src_ip       <= {96'h0, src_u[31:0]};
      parsed_meta.dst_ip       <= {96'h0, dst_u[31:0]};
      parsed_meta.src_port     <= sp_int[15:0];
      parsed_meta.dst_port     <= dp_int[15:0];
      parsed_meta.proto        <= pr_int[7:0];
      parsed_meta_valid        <= 1'b1;
      expected_hash_q.push_back(eh_int[31:0]);
      total++;
    end
    $fclose(fd);

    @(posedge aclk);
    parsed_meta_valid <= 1'b0;
    repeat (20) @(posedge aclk);

    if (observed_hash_q.size() < total) begin
      $display("tb_toeplitz_vs_golden: FAIL (observed=%0d expected=%0d)",
               observed_hash_q.size(), total);
      $finish;
    end

    for (int i = 0; i < total; i++) begin
      if (observed_hash_q[i] !== expected_hash_q[i]) begin
        fails++;
        if (fails <= 5) begin
          $display("[toeplitz tb] mismatch idx=%0d exp=%08x got=%08x",
                   i, expected_hash_q[i], observed_hash_q[i]);
        end
      end
    end

    if (fails == 0)
      $display("tb_toeplitz_vs_golden: PASS  (%0d/%0d vectors)", total, total);
    else
      $display("tb_toeplitz_vs_golden: FAIL  (%0d/%0d, %0d mismatches)", total-fails, total, fails);
    $finish;
  end

endmodule : tb_toeplitz_vs_golden
