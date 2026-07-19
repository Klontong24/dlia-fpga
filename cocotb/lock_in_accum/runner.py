"""
Python runner for the lock_in_accum cocotb test.

Overrides ACCUM_LEN=8, ACCUM_SHIFT=3 so result == mean of inputs.
Production values (1500, 11) work the same way logically -- they're just
slower to simulate.
"""
import os
from pathlib import Path

try:
    from cocotb_tools.runner import get_runner       # cocotb >= 2.0
except ImportError:
    from cocotb.runner import get_runner             # cocotb 1.x


HERE     = Path(__file__).resolve().parent
RTL_ROOT = HERE.parent.parent / "rtl"


def test_lock_in_accum():
    sim = os.getenv("SIM", "icarus")
    sources = [str(RTL_ROOT / "lock_in_accum.v")]

    build_dir = HERE / "sim_build"
    build_dir.mkdir(parents=True, exist_ok=True)

    runner = get_runner(sim)
    runner.build(
        sources=sources,
        hdl_toplevel="lock_in_accum",
        build_dir=str(build_dir),
        always=True,
        waves=True,
        timescale=("1ns", "1ps"),
        parameters={
            "ACCUM_LEN":   8,        # small window -> fast tests
            "ACCUM_SHIFT": 3,        # divide by 8 -> result = exact mean
        },
    )
    runner.test(
        hdl_toplevel="lock_in_accum",
        test_module="test_lock_in_accum",
        test_dir=str(HERE),
        waves=True,
    )


if __name__ == "__main__":
    test_lock_in_accum()
