"""
Python runner for the nco_mixer_pipe cocotb test.

Compiles BOTH my_nco.v and nco_mixer_pipe.v (hierarchical), and overrides
PHASE_INC to 2^22 for clean N=1024 samples/period testing.
"""
import os
import shutil
from pathlib import Path

try:
    from cocotb_tools.runner import get_runner       # cocotb >= 2.0
except ImportError:
    from cocotb.runner import get_runner             # cocotb 1.x


HERE     = Path(__file__).resolve().parent
RTL_ROOT = HERE.parent.parent / "rtl"


def test_nco_mixer_pipe():
    sim = os.getenv("SIM", "icarus")

    # Compile order doesn't matter for Verilog hierarchical references
    sources = [
        str(RTL_ROOT / "my_nco.v"),
        str(RTL_ROOT / "nco_mixer_pipe.v"),
    ]

    build_dir = HERE / "sim_build"
    build_dir.mkdir(parents=True, exist_ok=True)

    # my_nco does $readmemh("nco_lut.hex") at runtime; copy LUT into both
    # candidate cwds.
    lut_src = RTL_ROOT / "nco_lut.hex"
    shutil.copy(lut_src, build_dir / "nco_lut.hex")
    shutil.copy(lut_src, HERE      / "nco_lut.hex")

    runner = get_runner(sim)
    runner.build(
        sources=sources,
        hdl_toplevel="nco_mixer_pipe",
        build_dir=str(build_dir),
        always=True,
        waves=True,
        timescale=("1ns", "1ps"),
        parameters={"PHASE_INC": 1 << 22},      # 2^22 = exactly 1024 samples/period
    )
    runner.test(
        hdl_toplevel="nco_mixer_pipe",
        test_module="test_nco_mixer_pipe",
        test_dir=str(HERE),
        waves=True,
    )


if __name__ == "__main__":
    test_nco_mixer_pipe()
