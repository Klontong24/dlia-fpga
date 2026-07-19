"""
Python runner for the my_nco cocotb test.

Usage (from this directory):
    python runner.py
"""
import os
import shutil
from pathlib import Path

# cocotb 2.0+ moved `runner` to a separate package `cocotb-tools`.
# Fall back to the old path for cocotb 1.x.
try:
    from cocotb_tools.runner import get_runner       # cocotb >= 2.0
except ImportError:
    from cocotb.runner import get_runner             # cocotb 1.x


HERE     = Path(__file__).resolve().parent
RTL_ROOT = HERE.parent.parent / "rtl"                         # cocotb_tests/my_nco/ -> program_1/


def test_my_nco():
    sim = os.getenv("SIM", "icarus")

    sources = [str(RTL_ROOT / "my_nco.v")]

    build_dir = HERE / "sim_build"
    build_dir.mkdir(parents=True, exist_ok=True)

    # $readmemh resolves relative to vvp's cwd at runtime. Copy the LUT
    # into both build_dir and test_dir so either cwd works.
    lut_src = RTL_ROOT / "nco_lut.hex"
    shutil.copy(lut_src, build_dir / "nco_lut.hex")
    shutil.copy(lut_src, HERE      / "nco_lut.hex")

    runner = get_runner(sim)
    runner.build(
        sources=sources,
        hdl_toplevel="my_nco",
        build_dir=str(build_dir),
        always=True,
        waves=True,
        timescale=("1ns", "1ps"),
        # Build the production NCO with dither OFF so the mirror-FIX can be
        # verified deterministically (bit-exact, exact cardinals).
        # Dither (DITHER_EN=1, the production default) + its SFDR gain are
        # proven separately in cocotb_tests/my_nco_dither and my_nco_fixed.
        parameters={"DITHER_EN": 0},
    )
    runner.test(
        hdl_toplevel="my_nco",
        test_module="test_my_nco",
        test_dir=str(HERE),
        waves=True,
    )


if __name__ == "__main__":
    test_my_nco()
