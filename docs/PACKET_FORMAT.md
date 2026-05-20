<!--
  Author: John Bagshaw
  SPDX-License-Identifier: Apache-2.0
-->

# Packet format on AXI4-Stream

## 1. Ingress stream `s_axis_*`

512-bit AXI4-Stream, MSB-first, network byte order.

| Signal | Width | Notes |
|---|---|---|
| s_axis_tdata | 512 | raw Ethernet frame bytes, MSB-first |
| s_axis_tkeep | 64 | per-byte valid; only meaningful on EOP beat |
| s_axis_tuser | 32 | sideband, valid on SOP beat only (see below) |
| s_axis_tvalid | 1 | standard AXI-Stream |
| s_axis_tready | 1 | back-pressure from engine (datapath disabled = 0) |
| s_axis_tlast | 1 | EOP marker |

The first beat begins at the MAC destination address. There is **no
pre-parsed metadata in tdata**. The parser walks Ethernet -> IPv4 / IPv6
-> TCP / UDP in hardware.

### 1.1 `s_axis_tuser[31:0]` sideband (SOP beat only)

| Bit(s) | Field | Description |
|---|---|---|
| [0] | SOP flag | always 1 on SOP, used as defensive redundancy |
| [1] | ECT hint | ECN-capable transport hint from upstream (optional) |
| [7:2] | reserved | tied 0 |
| [15:8] | queue_id | ingress queue identifier, 0..255 |
| [31:16] | reserved | tied 0 |

The engine does not require ECT or queue_id; both default to 0 if the
upstream block does not provide them. If queue_id is absent, PFC hints
target qid=0.

### 1.2 Frame parsing rules

| Layer | Field expected | Action on parse failure |
|---|---|---|
| Ethernet | dst MAC, src MAC, ethertype | classify as L2-only flow |
| 802.1Q | optional VLAN tag (0x8100) | strip TCI, advance to inner ethertype |
| IPv4 | 0x0800; version, IHL, proto, src, dst | classify as L2-only on bad IHL |
| IPv6 | 0x86DD; next-header, src, dst (skip ext hdrs) | L2-only fallback |
| TCP / UDP | proto 6 / 17; src port, dst port | L3-only on other proto |

The 5-tuple feed into the hash engine is:
`{src_ip[127:0], dst_ip[127:0], src_port[15:0], dst_port[15:0], proto[7:0]}`.

For IPv4, the upper 96 bits of src_ip / dst_ip are zero-extended. For
L3-only flows, ports are zero. For L2-only flows, the hash engine receives
all zeros and writes into bucket 0; this is intentional and the L2-only
"flow" acts as a single catch-all bucket.

## 2. Egress packet stream `m_axis_*`

Mirrors ingress except the SOP-beat `tuser` is rewritten by the policy
engine:

| Bit(s) | Field | Description |
|---|---|---|
| [0] | SOP flag | 1 on SOP, 0 elsewhere |
| [1] | ECT hint | passed through |
| [7:2] | action_code | 6-bit action code (see enum below) |
| [8] | drop_mark | downstream drop FIFO consumes packets with this set |
| [15:9] | reserved | 0 |
| [31:16] | reserved | 0 |

The engine never gates packets. A DROP action emits the packet with
`drop_mark=1` and a downstream block is responsible for discarding it.
This is the only safe pattern for a non-blocking inline engine on a shared
backbone.

## 3. Action code enum (6 bits, values 0..63)

| Value | Name | Meaning |
|---|---|---|
| 0 | PASS | no action, forward unchanged |
| 1 | ECN_MARK | downstream rewriter must set CE in IPv4 / IPv6 ECN field |
| 2 | RATE_LIMIT_HINT | downstream shaper should reduce credit for this flow |
| 3 | DROP | drop_mark=1; downstream drops; counted as drop |
| 4 | PFC_PAUSE_HINT | emit on action stream; do not modify packet |
| 5..63 | reserved | parser must treat as PASS |

PFC is an L2 control event and is never carried on the packet stream. The
PFC hint is emitted on the separate `m_action_axis_*` stream.

## 4. Action stream `m_action_axis_*`

64-bit AXI-Stream, one beat per PFC hint event.

| Bit(s) | Field | Description |
|---|---|---|
| [7:0] | action_code | duplicated from the packet-stream action code |
| [15:8] | queue_id | qid for which PFC pause is recommended |
| [63:16] | reserved | 0 |

`m_action_axis_tvalid` asserts only when the policy engine produces a PFC
hint. The PFC hint is fired in parallel with the DROP action when the
PFC_ENABLE bit for that qid is set. The packet still emits on `m_axis_*`
with `action_code = DROP` and `drop_mark = 1`.

## 5. Endianness and bit ordering

All multi-byte fields are network byte order (big-endian on the wire) and
that order is preserved on the bus: the byte at offset 0 of the frame is
in `s_axis_tdata[511:504]`, byte 1 is in `[503:496]`, and so on. There is
no swap inside the engine.

The Toeplitz hash consumes the 5-tuple in the same network byte order as
the wire. This matches the Microsoft RSS reference implementation.

## 6. Packet alignment

Packets always begin on a beat boundary (SOP=1, tvalid=1). Packets always
end with `tlast=1` and a valid `tkeep` pattern indicating the trailing
byte count of the final beat. The engine accepts any tkeep pattern on the
EOP beat; mid-packet sparse tkeep is illegal and is treated as a malformed
packet (counted in STATUS.overflow and processed as L2-only).

No inter-packet gap is required on the bus. The engine handles
back-to-back SOPs.
