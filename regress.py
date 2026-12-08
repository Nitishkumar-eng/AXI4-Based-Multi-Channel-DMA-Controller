"""Compile the SystemVerilog bench once and exercise independent stall patterns."""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parent
seeds = [int(arg, 0) for arg in sys.argv[1:]] or [1, 17, 12345, 8675309]
with tempfile.TemporaryDirectory() as scratch:
    image = Path(scratch) / "dma.vvp"
    subprocess.run(["iverilog", "-g2012", "-Wall", "-s", "tb_dma", "-o", image,
                    "rtl/pravaha_dma.sv", "tb/dma_fixture.sv", "tb/tb_dma.sv"],
                   cwd=root, check=True)
    for seed in seeds:
        print(f"Running seed {seed}", flush=True)
        subprocess.run(["vvp", image, f"+seed={seed}"], check=True, timeout=60)
