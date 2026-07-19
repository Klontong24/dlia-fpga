"""
Python runner for the cordic_iq cocotb test.

Usage (from this directory):
    python runner.py                  # default simulator: icarus
    SIM=questa python runner.py       # use ModelSim/Questa (Linux/macOS env syntax)
    set SIM=questa & python runner.py # same, Windows cmd

Or via pytest:
    pytest runner.py -v
"""
import os
from pathlib import Path

# cocotb 2.0+ moved `runner` to a separate package `cocotb-tools`.
# Fall back to the old path for cocotb 1.x.
try:
    from cocotb_tools.runner import get_runner       # cocotb >= 2.0
except ImportError:
    from cocotb.runner import get_runner             # cocotb 1.x


HERE     = Path(__file__).resolve().parent
RTL_ROOT = HERE.parent.parent / "rtl"              # cocotb_tests/cordic_iq/ -> program_1/


def test_cordic_iq():
    sim = os.getenv("SIM", "icarus")

    sources = [str(RTL_ROOT / "cordic_iq.v")]

    runner = get_runner(sim)
    runner.build(
        sources=sources,                       # cocotb 2.0+: was `verilog_sources`
        hdl_toplevel="cordic_iq",
        build_dir=str(HERE / "sim_build"),
        always=True,
        waves=True,                            # generate .fst for GTKWave / surfer
        timescale=("1ns", "1ps"),              # else simulator precision = 1s -> can't represent 10ns clock
    )
    runner.test(
        hdl_toplevel="cordic_iq",
        test_module="test_cordic_iq",
        test_dir=str(HERE),
        waves=True,
    )


if __name__ == "__main__":
    test_cordic_iq()
