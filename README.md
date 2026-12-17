# ![AXI4-Based Multi-Channel DMA Controller · 30.4% fewer RTL cycles](docs/overview.svg)

[![CI status](https://github.com/Nitishkumar-eng/AXI4-Based-Multi-Channel-DMA-Controller/actions/workflows/mapped.yml/badge.svg?branch=main)](https://github.com/Nitishkumar-eng/AXI4-Based-Multi-Channel-DMA-Controller/actions/workflows/mapped.yml) [![MIT](https://img.shields.io/badge/license-MIT-087f70)](LICENSE)

**[Compare single and dual banks over the same 816 bytes](docs/results.md)**  
[Two-bank scheduling](#architecture) · [Run locally](#regression) · [Engineering portfolio](https://github.com/Nitishkumar-eng)

Pravaha (AXI-MCDE) is a parameterized memory-to-memory DMA controller. Clients can submit commands on several channels in the same clock cycle. A round-robin scheduler grants one burst at a time so a large copy yields to other queued channels. Two burst buffers overlap reads and writes.

[Architecture](#architecture) · [Transfer lifecycle](#transfer-lifecycle) · [UVM](#uvm-entry-point) · [Releases](https://github.com/Nitishkumar-eng/AXI4-Based-Multi-Channel-DMA-Controller/releases)

| Verification | Details |
|---|---|
| [Run locally](#regression) | `python3 regress.py` after setup |
| Regression | Eight scenarios per seed across four seeds, plus a separate UVM run. |
| Scope | Round-robin scheduling arbitrates bursts. The original single-bank traces are historical examples. |

## Architecture

```mermaid
flowchart TD
    C[Per-channel command slots] --> G[Round-robin grant]
    G --> S[Limit by length and both 4 KiB boundaries]
    S --> R[AR and R controller]
    R --> A[Ping bank]
    R --> B[Pong bank]
    A --> W[Independent AW and W handshakes]
    B --> W
    W --> D[B response and retirement]
    D --> C
```

One bank fills while the other drains. Each handoff saves the destination, channel and length for the writer. A stalled response prevents bank reuse. A failed write discards a younger read from the same command after draining any outstanding AXI read. Other channels retain their work.

[Performance comparison and synthesis report](docs/results.md) · [Regression runs](../../actions)

## Simulation waveforms (original single-bank design)

These are rising-edge samples from the self-checking Icarus testbench. A transfer occurs when VALID and READY are both high at the same edge. Both scenarios passed the memory and completion checks.

### Single-word copy

Channel 0 copies four bytes from `0x0040` to `0x2000`. Follow the read address (AR), read data (R), write address and data (AW/W), then write response (B). The completion pulse follows the accepted response by one clock.

![Single-word AXI4 transfer with command, five AXI channels and completion](docs/waveforms/single-word.svg)

### Source boundary and write backpressure

A 44-byte copy starts at `0x0FF8`. Only two words fit before the 4 KiB boundary. The memory accepts both write data beats while it holds AWREADY low. The next read starts at `0x1000`. The figure shows the first 25 sampled edges of this transfer.

![Two-beat burst ending at the source page boundary with write data accepted before address](docs/waveforms/boundary-split.svg)

To inspect the full-resolution waveform in GTKWave, run the following from the repository root. Use `+case=0` for the single-word copy or `+case=1` for the boundary split.

```sh
iverilog -g2012 -s tb_waveform -o /tmp/pravaha-wave.vvp rtl/pravaha_dma.sv tb/dma_fixture.sv tb/tb_waveform.sv
vvp /tmp/pravaha-wave.vvp +case=1 +seed=17 +dump
gtkwave pravaha.vcd
```

## Interface and integration

The default configuration has four channels, 32-bit byte addresses, 32-bit data and 16 beats per burst. Set CHANNELS to a positive integer and MAX_BEATS to 1–256. All signals use the rising edge of clk. Synchronous active-low reset flushes commands and status. Reset the connected AXI fabric and target together with the DMA.

| Port | Contract |
|---|---|
| cmd_valid, cmd_ready | Per-channel handshake. Hold the command stable until accepted. Each channel holds one command until retirement. |
| cmd_src, cmd_dst, cmd_bytes | Three packed buses, 32 bits per channel. Channel zero uses bits 31–0. Addresses and positive byte counts must be multiples of four. |
| done, error | Per-channel one-cycle completion pulses. Invalid alignment, zero length and 32-bit address wrap produce error without bus traffic. Latch pulses if software needs sticky status. |
| m_ar*, m_r*, m_aw*, m_w*, m_b* | Single-ID AXI4 manager, INCR bursts, full-width transfers, up to one read and one write in flight. AW and W handshake independently. Tie optional request attributes and fixed ID outputs to integration-appropriate constants. |

Provide ordinary memory with disjoint source and destination ranges and avoid races between channels. The streaming forward copy does not implement memmove semantics. The command interface can connect to a processor through a separate register block.

## Transfer lifecycle

1. Capture the descriptor and select a pending channel, starting at the arbitration cursor.
2. Limit the burst by remaining bytes, buffer depth and distance to **both** next 4 KiB boundaries.
3. Issue AR and collect R beats through RLAST. A failing read response drains the burst and aborts before writing it.
4. Present AW and buffered W independently. Advance addresses at bank handoff so the next read can start. Retire the final burst only after its B response. Earlier successful bursts stay committed. A slave may have modified memory before reporting a write error.

## Regression

From this directory, run `python3 regress.py` with Icarus Verilog and vvp on PATH. To replay one stall pattern, run `python3 regress.py 17`. The default runner executes four seeds. Each case starts with a fresh memory pattern and compares all 8192 words against a separately calculated expected image. The bench checks stalled payload stability, burst boundaries and length, round-robin grant order, completion status, and a timeout.

| Scenario bin | Checked behavior |
|---|---|
| 0 | Single-beat copy |
| 1 | Source boundary split, W completes before AW |
| 2 | Destination boundary split, AW completes before W |
| 3 | Three concurrent commands, interleaved at burst boundaries |
| 4 | Zero count, unaligned source, non-word count |
| 5 | Read error midway through second burst, no writes for failing burst |
| 6 | Write error on second burst, third read prefetched and discarded, no third write |
| 7 | Source/destination wraparound and unaligned destination |

Coverage counts completed, checked scenarios. It is distinct from line, toggle and exhaustive AXI protocol coverage.

## UVM entry point

The optional UVM test uses sequence items, a sequencer and a driver to run the same checked scenarios. In a UVM-enabled simulator compile rtl/pravaha_dma.sv, tb/dma_fixture.sv and uvm/uvm_top.sv in order with uvm_pkg and the UVM macros available. Elaborate uvm_top_dma. The portable regression uses tb/tb_dma.sv as its entry point. Both share the memory model, assertions and scoreboard.
