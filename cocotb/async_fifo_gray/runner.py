"""
Python runner for the async_fifo_gray cocotb test.
"""
import os
from pathlib import Path

try:
    from cocotb_tools.runner import get_runner       # cocotb >= 2.0
except ImportError:
    from cocotb.runner import get_runner             # cocotb 1.x


HERE     = Path(__file__).resolve().parent
RTL_ROOT = HERE.parent.parent / "rtl"


def test_async_fifo_gray():
    sim = os.getenv("SIM", "icarus")
    sources = [str(RTL_ROOT / "async_fifo_gray.v")]

    build_dir = HERE / "sim_build"
    build_dir.mkdir(parents=True, exist_ok=True)

    runner = get_runner(sim)
    runner.build(
        sources=sources,
        hdl_toplevel="async_fifo_gray",
        build_dir=str(build_dir),
        always=True,
        waves=True,
        timescale=("1ns", "1ps"),
        # WIDTH=14, DEPTH=16 (defaults) -- no override needed
    )
    runner.test(
        hdl_toplevel="async_fifo_gray",
        test_module="test_async_fifo_gray",
        test_dir=str(HERE),
        waves=True,
    )


if __name__ == "__main__":
    test_async_fifo_gray()
