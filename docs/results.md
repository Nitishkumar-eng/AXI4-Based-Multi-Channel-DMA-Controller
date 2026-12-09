# Buffering experiment

Three channels each copy 68 bytes (204 bytes total) with an eight-beat limit. The same LFSR seeds drive backpressure in both builds. Case 3 counts clocks from command acceptance through the fixture observing all completions, excluding the final three guard cycles. Overlap counts clocks when the read engine is accepting data while AW, W or B is active. Stalls count toward this measure.

| Seed | Original cycles | Two-bank cycles | Overlap clocks |
|---:|---:|---:|---:|
| 1 | 307 | 218 | 88 |
| 17 | 284 | 206 | 90 |
| 12345 | 334 | 216 | 82 |
| 8675309 | 280 | 199 | 92 |

Across four runs the same 816 bytes took 1,205 cycles before and 839 after, a **30.4% reduction**. Aggregate throughput rose from 0.677 to 0.973 bytes/clock. This compares simulated cycles under a specific memory model. No operating frequency or silicon bandwidth is assumed.

## Reproduce

Run `python3 regress.py` and filter for `METRIC case=3`. The table was measured with Verilator (Python distribution 5.48.0), using the following commands.

```sh
verilator-cli --binary --timing -Wno-fatal --top tb_dma rtl/pravaha_dma.sv tb/dma_fixture.sv tb/tb_dma.sv
for seed in 1 17 12345 8675309; do obj_dir/Vtb_dma +seed=$seed; done
```

For the baseline, extract the RTL with `git show 113d973:rtl/pravaha_dma.sv > /tmp/original.sv` and substitute that source in the compile command. Use a temporary copy of the fixture with the overlap assertion removed and case 6 expecting two reads. The original engine could not prefetch.

## Generic synthesis

Run `yosys -s synth.ys` or `yowasp-yosys -s synth.ys`. [Yosys 0.71 output](synthesis.txt) uses the default four channels and 16 beats per bank. The design produces 7,689 generic cells, including 2,346 multiplexers and 1,510 flip-flops. The two 16 × 32 banks account for 1,024 storage bits. This technology-independent synthesis skips ABC. Cell count is sensitive to memory inference and tool version. Timing and physical area require a target library and constraints.
