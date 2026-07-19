"""
cocotb testbench for lock_in_accum.v

DUT: 4-channel accumulator with arithmetic right-shift scaling.
     For every ACCUM_LEN valid_in pulses:
       result[i] = sum(mixer[i] over ACCUM_LEN) >>> ACCUM_SHIFT
       new_data pulses 1 cycle
       accumulators reset

Parameters overridden by runner.py:
       ACCUM_LEN   = 8         (vs 1500 production)
       ACCUM_SHIFT = 3         (vs 11)
     -> result = exact mean of inputs

Tests:
  1. test_constant_input     - 4 channels constant, result == constant
  2. test_bit_exact_model    - random input, vs Python model
  3. test_new_data_pulse_width - pulse exactly 1 cycle wide
  4. test_valid_gating       - pause valid_in -> counter freezes
  5. test_back_to_back       - 2 windows in a row, no leakage
"""
import random
from pathlib import Path

import cocotb
from cocotb.triggers import RisingEdge, Timer
from cocotb.clock import Clock


async def after_edge(dut):
    """Wait for rising edge AND let NBAs propagate (cocotb 2.0 quirk)."""
    await RisingEdge(dut.clk)
    await Timer(1, units="ps")


# ---- Parameters (MUST match build override) --------------------------------
ACCUM_LEN   = 8
ACCUM_SHIFT = 3
IN_W        = 30
OUT_W       = 32


# ---- Bus helpers -----------------------------------------------------------

def to_uint(val, width):
    return int(val) & ((1 << width) - 1)


def to_signed(val, width):
    val = int(val)
    if val & (1 << (width - 1)):
        val -= 1 << width
    return val


# ---- Python model (bit-exact mirror of the RTL accumulator) ----------------

def lock_in_model(samples_per_ch, accum_len=ACCUM_LEN, accum_shift=ACCUM_SHIFT):
    """
    samples_per_ch : list of 4 lists, each holding the input stream for one channel
                     in driving order.
    Returns list of (r_IA, r_QA, r_Ir, r_Qr) tuples, one per completed window.
    """
    n_batches = len(samples_per_ch[0]) // accum_len
    out = []
    for b in range(n_batches):
        batch = []
        for ch in range(4):
            s = sum(samples_per_ch[ch][b*accum_len : (b+1)*accum_len])
            r = s >> accum_shift                  # Python >> is arithmetic for ints
            # Truncate to 32-bit signed (as the RTL does on assignment)
            r &= (1 << OUT_W) - 1
            if r & (1 << (OUT_W - 1)):
                r -= 1 << OUT_W
            batch.append(r)
        out.append(tuple(batch))
    return out


# ---- Common driving routines ------------------------------------------------

async def reset(dut, cycles=5):
    dut.rst_n.value        = 0
    dut.valid_in.value     = 0
    dut.mixer_I_A.value    = 0
    dut.mixer_Q_A.value    = 0
    dut.mixer_I_ref.value  = 0
    dut.mixer_Q_ref.value  = 0
    for _ in range(cycles):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    await RisingEdge(dut.clk)


async def drive_and_collect(dut, samples_per_ch, gap_cycles=0, debug=False):
    """
    Drive N samples (back-to-back if gap_cycles=0).
    Returns list of results captured every time new_data fires.
    """
    results = []
    N = len(samples_per_ch[0])

    for k in range(N):
        dut.mixer_I_A.value   = to_uint(int(samples_per_ch[0][k]), IN_W)
        dut.mixer_Q_A.value   = to_uint(int(samples_per_ch[1][k]), IN_W)
        dut.mixer_I_ref.value = to_uint(int(samples_per_ch[2][k]), IN_W)
        dut.mixer_Q_ref.value = to_uint(int(samples_per_ch[3][k]), IN_W)
        dut.valid_in.value    = 1
        # cocotb 2.0: RisingEdge fires before NBA propagation. Add tiny delay
        # so reads below see the post-edge (post-NBA) values.
        await RisingEdge(dut.clk)
        await Timer(1, units="ps")

        if debug:
            try:
                cnt_v  = int(dut.cnt.value)
                lst_v  = int(dut.cnt_last.value)
                vi_v   = int(dut.valid_in.value)
            except Exception:
                cnt_v, lst_v, vi_v = -1, -1, -1
            dut._log.info(
                f"  iter={k:2d}  valid_in={vi_v}  cnt={cnt_v:2d}  cnt_last={lst_v}  "
                f"new_data={int(dut.new_data.value)}  "
                f"result_I_A={to_signed(dut.result_I_A.value, OUT_W)}"
            )

        if dut.new_data.value == 1:
            results.append((
                to_signed(dut.result_I_A.value,   OUT_W),
                to_signed(dut.result_Q_A.value,   OUT_W),
                to_signed(dut.result_I_ref.value, OUT_W),
                to_signed(dut.result_Q_ref.value, OUT_W),
            ))

        # Optional idle gap between samples (valid_in low)
        if gap_cycles:
            dut.valid_in.value = 0
            for _ in range(gap_cycles):
                await RisingEdge(dut.clk)

    dut.valid_in.value = 0
    return results


# ---- Test 1: constant input ------------------------------------------------

@cocotb.test()
async def test_constant_input(dut):
    """Each channel gets a different constant. Result == constant."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)

    consts = [100, -200, 300, -400]
    samples = [[c] * ACCUM_LEN for c in consts]

    results = await drive_and_collect(dut, samples)

    assert len(results) == 1, f"Expected 1 result, got {len(results)}"
    r = results[0]
    dut._log.info(f"Constants in : {consts}")
    dut._log.info(f"Results out  : {list(r)}")
    for ch, (got, exp) in enumerate(zip(r, consts)):
        assert got == exp, f"Channel {ch}: got {got}, expected {exp}"


# ---- Test 2: random input, bit-exact vs model -------------------------------

@cocotb.test()
async def test_bit_exact_model(dut):
    """Random inputs, compare RTL output to Python model bit-exactly."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)

    random.seed(0xC0C07B)
    N_BATCHES = 5
    N_TOTAL   = N_BATCHES * ACCUM_LEN

    # Inputs within ±2^28 to keep sum well below 32-bit overflow
    MAX = 1 << 28
    samples = [
        [random.randint(-MAX, MAX) for _ in range(N_TOTAL)]
        for _ in range(4)
    ]

    rtl_results = await drive_and_collect(dut, samples)
    exp_results = lock_in_model(samples)

    assert len(rtl_results) == len(exp_results) == N_BATCHES

    for b, (rtl, exp) in enumerate(zip(rtl_results, exp_results)):
        for ch, name in enumerate(["I_A", "Q_A", "I_ref", "Q_ref"]):
            assert rtl[ch] == exp[ch], (
                f"Batch {b} {name}: RTL={rtl[ch]} != model={exp[ch]} "
                f"(diff {rtl[ch] - exp[ch]})"
            )

    dut._log.info(f"BIT-EXACT vs model: {N_BATCHES} batches x 4 channels match")


# ---- Test 3: new_data pulse width ------------------------------------------

@cocotb.test()
async def test_new_data_pulse_width(dut):
    """new_data must be HIGH for exactly 1 clock cycle per window."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)

    # Drive 8 valid samples
    dut.mixer_I_A.value    = to_uint(50, IN_W)
    dut.mixer_Q_A.value    = 0
    dut.mixer_I_ref.value  = 0
    dut.mixer_Q_ref.value  = 0
    dut.valid_in.value     = 1

    high_cycles = 0
    fired       = False

    for k in range(ACCUM_LEN + 5):     # a few extra cycles after
        await RisingEdge(dut.clk)
        if dut.new_data.value == 1:
            high_cycles += 1
            fired = True
        elif fired:
            # new_data went LOW after firing; stop counting
            break

    dut.valid_in.value = 0

    assert fired,             "new_data never asserted"
    assert high_cycles == 1,  f"new_data was HIGH for {high_cycles} cycles, expected exactly 1"
    dut._log.info(f"new_data pulse width = {high_cycles} cycle  OK")


# ---- Test 4: valid_in gating ------------------------------------------------

@cocotb.test()
async def test_valid_gating(dut):
    """Pause valid_in mid-window. Counter must freeze; result still correct."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)

    X = 1000

    # Drive 8 samples but with 3-cycle idle gap between each
    samples = [[X] * ACCUM_LEN] * 4
    results = await drive_and_collect(dut, samples, gap_cycles=3)

    assert len(results) == 1, f"Expected 1 result, got {len(results)}"
    # All 4 channels should equal X (constants summed and meaned)
    for ch, got in enumerate(results[0]):
        assert got == X, f"Channel {ch} after gating: got {got}, expected {X}"

    dut._log.info("Valid-in gating OK (accumulator freezes during idle)")


# ---- Test 5: back-to-back windows ------------------------------------------

@cocotb.test()
async def test_back_to_back(dut):
    """Two back-to-back windows: second result must NOT inherit first's accumulator."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)

    # Window 1: all 4 channels = +1000
    # Window 2: all 4 channels = -500
    samples = [
        [1000]*ACCUM_LEN + [-500]*ACCUM_LEN,
    ] * 4

    results = await drive_and_collect(dut, samples)

    assert len(results) == 2, f"Expected 2 results, got {len(results)}"
    for ch, got in enumerate(results[0]):
        assert got ==  1000, f"Window 1 ch{ch}: got {got}, expected 1000"
    for ch, got in enumerate(results[1]):
        assert got == -500,  f"Window 2 ch{ch}: got {got}, expected -500"

    dut._log.info("Back-to-back windows: clean separation, no leakage")
