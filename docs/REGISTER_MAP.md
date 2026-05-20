<!--
  Author: John Bagshaw
  SPDX-License-Identifier: Apache-2.0
-->

# Register map

All registers are 32-bit AXI-Lite, base 0x0000_0000, little-endian on the
AXI-Lite bus. Reserved bits are RO and read 0. Writes to reserved bits
are ignored. All global counters saturate at 0xFFFF_FFFF and never wrap.

## 1. Register table

| Offset | Name | Access | Reset | Description |
|---|---|---|---|---|
| 0x000 | IP_ID | RO | 0xC0FFEE01 | identifier, fixed |
| 0x004 | IP_VERSION | RO | 0x00010000 | { major[31:16], minor[15:0] } |
| 0x008 | SCRATCH | RW | 0x00000000 | boot self-test scratch register |
| 0x00C | CONTROL | RW | 0x00000000 | b0=enable, b1=clear_stats, b2=clear_flow_table; b1, b2 self-clear |
| 0x010 | STATUS | RO | 0x00000000 | b0=ready, b1=overflow, b2=cdc_error |
| 0x020 | TH_MARK | RW | 96 | score >= this -> ECN_MARK |
| 0x024 | TH_RATE_LIMIT | RW | 160 | score >= this -> RATE_LIMIT_HINT |
| 0x028 | TH_DROP | RW | 224 | score >= this -> DROP |
| 0x02C | BURST_RATIO_TH | RW | 4 | burst flag if rate_fast > th * rate_slow; Q4.0, 0..15 |
| 0x030 | IA_COMPRESS_TH | RW | 32 | inter-arrival compress threshold in cycles |
| 0x040 | W_BYTE | RW | 48 | score weight, 8-bit unsigned, 0..255 |
| 0x044 | W_PKT | RW | 32 | score weight |
| 0x048 | W_QD | RW | 64 | score weight |
| 0x04C | W_ECN | RW | 64 | score weight |
| 0x050 | W_BURST | RW | 48 | score weight |
| 0x054 | W_IA | RW | 32 | score weight |
| 0x058 | reserved | RO | 0 | reserved |
| 0x05C | reserved | RO | 0 | reserved |
| 0x080 | TOEPLITZ_KEY[0] | RW | 0x6d5a56da | hash key, big-endian byte order on the wire |
| 0x084 | TOEPLITZ_KEY[1] | RW | 0x255b0ec2 | |
| 0x088 | TOEPLITZ_KEY[2] | RW | 0x4167253d | |
| 0x08C | TOEPLITZ_KEY[3] | RW | 0x43a38fb0 | |
| 0x090 | TOEPLITZ_KEY[4] | RW | 0xd0ca2bcb | |
| 0x094 | TOEPLITZ_KEY[5] | RW | 0xae7b30b4 | |
| 0x098 | TOEPLITZ_KEY[6] | RW | 0x77cb2da3 | |
| 0x09C | TOEPLITZ_KEY[7] | RW | 0x8030f20c | |
| 0x0A0 | TOEPLITZ_KEY[8] | RW | 0x6a42b73b | |
| 0x0A4 | TOEPLITZ_KEY[9] | RW | 0xbeac01fa | |
| 0x0C0 | PFC_ENABLE_BMP[0] | RW | 0 | qid 0..31 enable bitmap |
| 0x0C4 | PFC_ENABLE_BMP[1] | RW | 0 | qid 32..63 |
| 0x0C8 | PFC_ENABLE_BMP[2] | RW | 0 | qid 64..95 |
| 0x0CC | PFC_ENABLE_BMP[3] | RW | 0 | qid 96..127 |
| 0x0D0 | PFC_ENABLE_BMP[4] | RW | 0 | qid 128..159 |
| 0x0D4 | PFC_ENABLE_BMP[5] | RW | 0 | qid 160..191 |
| 0x0D8 | PFC_ENABLE_BMP[6] | RW | 0 | qid 192..223 |
| 0x0DC | PFC_ENABLE_BMP[7] | RW | 0 | qid 224..255 |
| 0x100 | GLOBAL_PKT_COUNT | RO | 0 | total packets observed, saturating |
| 0x104 | GLOBAL_BYTE_COUNT_LO | RO | 0 | total bytes, lower 32 |
| 0x108 | GLOBAL_BYTE_COUNT_HI | RO | 0 | total bytes, upper 32 |
| 0x10C | GLOBAL_MARK_COUNT | RO | 0 | ECN marks emitted, saturating |
| 0x110 | GLOBAL_RATE_LIMIT_COUNT | RO | 0 | RATE_LIMIT_HINT actions, saturating |
| 0x114 | GLOBAL_DROP_COUNT | RO | 0 | DROP actions, saturating |
| 0x118 | GLOBAL_PFC_COUNT | RO | 0 | PFC_PAUSE_HINT actions, saturating |
| 0x11C | FLOW_TABLE_EVICTIONS | RO | 0 | LRU evictions, saturating |
| 0x200 | FLOW_SEL_INDEX | RW | 0 | bucket index 0..4095 to inspect |
| 0x204 | FLOW_SEL_WAY | RW | 0 | way 0..3 to inspect |
| 0x208 | FLOW_SEL_VALID | RO | 0 | selected entry valid bit |
| 0x20C | FLOW_SEL_PKT_COUNT | RO | 0 | selected entry packet count |
| 0x210 | FLOW_SEL_BYTE_COUNT_LO | RO | 0 | selected entry byte count, lower 32 |
| 0x214 | FLOW_SEL_BYTE_COUNT_HI | RO | 0 | selected entry byte count, upper 8 in [7:0] |
| 0x218 | FLOW_SEL_SCORE | RO | 0 | selected entry congestion score in [7:0] |
| 0x21C | FLOW_SEL_LAST_ACTION | RO | 0 | selected entry last action in [5:0] |

## 2. Microsoft RSS standard Toeplitz key

The 40-byte RSS standard key, as documented in Microsoft's NDIS RSS
specification, is the reset value of `TOEPLITZ_KEY[0..9]`. Byte order on
the wire (big-endian, byte 0 first):

```
6d 5a 56 da 25 5b 0e c2 41 67 25 3d 43 a3 8f b0
d0 ca 2b cb ae 7b 30 b4 77 cb 2d a3 80 30 f2 0c
6a 42 b7 3b be ac 01 fa
```

When packed into 32-bit registers MSB-first:
`TOEPLITZ_KEY[0] = 0x6d5a56da`, `[1] = 0x255b0ec2`, ... `[9] = 0xbeac01fa`.

The host MAY overwrite the key at any time. The hash engine samples the
key when CONTROL.enable transitions from 0 to 1, or on a host-explicit
clear_flow_table pulse. Mid-stream key changes are not supported and will
produce inconsistent hash buckets for in-flight flows.

## 3. CONTROL semantics

| Bit | Name | Behavior |
|---|---|---|
| [0] | enable | when 0, parser stops accepting new packets after the current packet completes; when 1, datapath runs |
| [1] | clear_stats | self-clearing; on rising edge, all GLOBAL_* counters reset to 0 atomically on aclk_data |
| [2] | clear_flow_table | self-clearing; engine walks all 16,384 entries to invalidate; STATUS.ready=0 during clear; host must hold enable=0 throughout |
| [31:3] | reserved | tied 0 |

## 4. STATUS semantics

| Bit | Name | Behavior |
|---|---|---|
| [0] | ready | 1 when engine is enabled and not clearing |
| [1] | overflow | sticky; set on malformed packet or counter saturation event; cleared by write-to-clear on this register only when host writes 1 to bit |
| [2] | cdc_error | sticky; set if CDC handshake times out (Phase 2 safety) |
| [31:3] | reserved | 0 |

## 5. Flow inspection mechanism

To inspect a single entry from the host, the sequence is:

1. Write `FLOW_SEL_INDEX = bucket` (0..4095).
2. Write `FLOW_SEL_WAY = way` (0..3).
3. The engine latches the selected entry into FLOW_SEL_* RO registers on
   the next idle cycle. The latch is best-effort and may be skipped if the
   bucket is being written by the datapath at the same time; the host
   should re-read FLOW_SEL_VALID and the value pair twice to confirm
   stability for non-stop streaming.

This mechanism is for telemetry and unit-test access. It is not a
production flow-dump path. Phase 2 may add a DMA-based table dump.

## 6. Defaults summary

| Group | Default values |
|---|---|
| Thresholds | TH_MARK=96, TH_RATE_LIMIT=160, TH_DROP=224 |
| Burst / IA | BURST_RATIO_TH=4, IA_COMPRESS_TH=32 |
| Weights | W_BYTE=48, W_PKT=32, W_QD=64, W_ECN=64, W_BURST=48, W_IA=32 |
| PFC enable | all zero (PFC disabled on every qid by default) |
| Hash key | Microsoft RSS standard 40-byte key |

The sum of default weights is 288, which is greater than 256 by design.
This permits saturation at 8-bit output when several congestion signals
combine, while keeping any single signal below saturation in isolation.
