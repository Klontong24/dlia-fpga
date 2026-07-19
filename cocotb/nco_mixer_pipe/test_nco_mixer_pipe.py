"""
cocotb testbench for nco_mixer_pipe.v

DUT: NCO + IQ mixer with 2-stage pipeline. Wraps my_nco internally.
     - Input  : DATA_A (14-bit signed), DATA_B (14-bit signed)
     - Output : mixer_{I,Q}_{A,ref} (30-bit signed = 14*16)
     - Math   : I = DATA * cos(wt),  Q = -(DATA * sin(wt))   [e^(-jwt)]
     - Latency: NCO (3) + mixer (2) = 5 cycles from rst release

Tests (with PHASE_INC overridden to 2^22 for N=1024 samples/period):
  1. test_static_input        - DATA const, bit-exact vs Python model
  2. test_q_sign              - Q must be negated sin (e^(-jwt) convention)
  3. test_channel_independence - A and B processed independently
  4. test_coherent_demod      - lock-in magnitude conservation
"""
from pathlib import Path

import cocotb
from cocotb.triggers import RisingEdge
from cocotb.clock import Clock
import numpy as np


# ---- Parameters (must match build override) --------------------------------
DATA_W    = 14
OUT_W     = 30
NCO_OUT_W = 16
PHASE_W   = 32
TBL_W     = 8

PHASE_INC_TEST = 1 << 22                            # 2^22 = 4194304 -> 1024 samples/period
N_PERIOD       = (1 << PHASE_W) // PHASE_INC_TEST   # = 1024

FULL_DATA = 1 << (DATA_W - 1)                       # 8192
FULL_NCO  = 1 << (NCO_OUT_W - 1)                    # 32768

LATENCY = 5                                          # NCO 3 + mixer 2

# Reuse the LUT copied by runner.py
LUT_PATH = Path(__file__).resolve().parent / "nco_lut.hex"


# ---- Python model of the NCO (same as my_nco testbench) --------------------

def load_lut(path=LUT_PATH):
    vals = []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("//"):
                continue
            v = int(line, 16)
            if v & (1 << (NCO_OUT_W - 1)):
                v -= 1 << NCO_OUT_W
            vals.append(v)
    return vals


def nco_model(phase_acc, lut):
    """Bit-exact model of my_nco: phase_acc -> (sin, cos)."""
    quad    = (phase_acc >> (PHASE_W - 2)) & 0b11
    idx     = (phase_acc >> (PHASE_W - 2 - TBL_W)) & ((1 << TBL_W) - 1)
    idx_mir = (~idx) & ((1 << TBL_W) - 1)

    if   quad == 0b00: s_a, c_a, ns, nc = idx,     idx_mir, 0, 0
    elif quad == 0b01: s_a, c_a, ns, nc = idx_mir, idx,     0, 1
    elif quad == 0b10: s_a, c_a, ns, nc = idx,     idx_mir, 1, 1
    else:              s_a, c_a, ns, nc = idx_mir, idx,     1, 0
    sin = -lut[s_a] if ns else lut[s_a]
    cos = -lut[c_a] if nc else lut[c_a]
    return sin, cos


# ---- Bus helpers -----------------------------------------------------------

def to_uint(val, width):
    return int(val) & ((1 << width) - 1)


def to_signed(val, width):
    val = int(val)
    if val & (1 << (width - 1)):
        val -= 1 << width
    return val


async def reset(dut, cycles=5):
    dut.rst_n.value  = 0
    dut.DATA_A.value = 0
    dut.DATA_B.value = 0
    for _ in range(cycles):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    await RisingEdge(dut.clk)


async def wait_first_valid(dut, timeout=LATENCY + 5):
    for _ in range(timeout):
        await RisingEdge(dut.clk)
        if dut.valid_out.value == 1:
            return
    raise TimeoutError("valid_out never asserted")


# ---- Test 1: static input, bit-exact ---------------------------------------

@cocotb.test()
async def test_static_input(dut):
    """
    DATA_A and DATA_B held constant. Mixer outputs must equal
    DATA * (NCO model output) bit-exactly.
    """
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())

    SCALE_A =  4000        # arbitrary constants within 14-bit signed
    SCALE_B = -3000

    dut.DATA_A.value = to_uint(SCALE_A, DATA_W)
    dut.DATA_B.value = to_uint(SCALE_B, DATA_W)
    await reset(dut)
    # Drive again post-reset (collect_samples needs steady inputs)
    dut.DATA_A.value = to_uint(SCALE_A, DATA_W)
    dut.DATA_B.value = to_uint(SCALE_B, DATA_W)

    await wait_first_valid(dut)

    # Collect N_PERIOD samples
    rtl_I_A, rtl_Q_A, rtl_I_ref, rtl_Q_ref = [], [], [], []
    rtl_I_A.append(to_signed(dut.mixer_I_A.value,   OUT_W))
    rtl_Q_A.append(to_signed(dut.mixer_Q_A.value,   OUT_W))
    rtl_I_ref.append(to_signed(dut.mixer_I_ref.value, OUT_W))
    rtl_Q_ref.append(to_signed(dut.mixer_Q_ref.value, OUT_W))

    while len(rtl_I_A) < N_PERIOD:
        await RisingEdge(dut.clk)
        if dut.valid_out.value == 1:
            rtl_I_A.append(to_signed(dut.mixer_I_A.value,   OUT_W))
            rtl_Q_A.append(to_signed(dut.mixer_Q_A.value,   OUT_W))
            rtl_I_ref.append(to_signed(dut.mixer_I_ref.value, OUT_W))
            rtl_Q_ref.append(to_signed(dut.mixer_Q_ref.value, OUT_W))

    # Build expected from Python model
    lut = load_lut()
    phase = 0
    exp_I_A, exp_Q_A, exp_I_ref, exp_Q_ref = [], [], [], []
    for _ in range(N_PERIOD):
        sin_v, cos_v = nco_model(phase, lut)
        exp_I_A.append(SCALE_A * cos_v)
        exp_Q_A.append(-(SCALE_A * sin_v))
        exp_I_ref.append(SCALE_B * cos_v)
        exp_Q_ref.append(-(SCALE_B * sin_v))
        phase = (phase + PHASE_INC_TEST) & ((1 << PHASE_W) - 1)

    rtl_I_A   = np.array(rtl_I_A)
    rtl_Q_A   = np.array(rtl_Q_A)
    rtl_I_ref = np.array(rtl_I_ref)
    rtl_Q_ref = np.array(rtl_Q_ref)
    exp_I_A   = np.array(exp_I_A)
    exp_Q_A   = np.array(exp_Q_A)
    exp_I_ref = np.array(exp_I_ref)
    exp_Q_ref = np.array(exp_Q_ref)

    for name, rtl, exp in [
        ("I_A",   rtl_I_A,   exp_I_A),
        ("Q_A",   rtl_Q_A,   exp_Q_A),
        ("I_ref", rtl_I_ref, exp_I_ref),
        ("Q_ref", rtl_Q_ref, exp_Q_ref),
    ]:
        if not (rtl == exp).all():
            bad = np.where(rtl != exp)[0]
            first = bad[0]
            dut._log.error(
                f"{name} mismatch at sample {first}: "
                f"DUT={rtl[first]}, model={exp[first]}, "
                f"diff={rtl[first] - exp[first]}"
            )
        assert (rtl == exp).all(), f"{name} not bit-exact vs Python model"

    dut._log.info(f"BIT-EXACT match: 4 streams x {N_PERIOD} samples each")


# ---- Test 2: Q sign convention ---------------------------------------------

@cocotb.test()
async def test_q_sign(dut):
    """At a phase where sin > 0 and DATA > 0, Q must be NEGATIVE (e^(-jwt))."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())

    SCALE = 4000
    dut.DATA_A.value = to_uint(SCALE, DATA_W)
    dut.DATA_B.value = 0
    await reset(dut)
    dut.DATA_A.value = to_uint(SCALE, DATA_W)
    dut.DATA_B.value = 0

    await wait_first_valid(dut)

    # Capture (I, Q) pairs over one full NCO period
    lut = load_lut()
    phase = 0
    n_positive_sin_samples = 0
    n_negative_q = 0

    samples = []
    samples.append((to_signed(dut.mixer_I_A.value, OUT_W),
                    to_signed(dut.mixer_Q_A.value, OUT_W)))
    while len(samples) < N_PERIOD:
        await RisingEdge(dut.clk)
        if dut.valid_out.value == 1:
            samples.append((to_signed(dut.mixer_I_A.value, OUT_W),
                            to_signed(dut.mixer_Q_A.value, OUT_W)))

    # For every sample where the model says sin > 0, RTL Q must be < 0
    # (because Q = -DATA * sin and DATA = +SCALE > 0)
    phase = 0
    for k, (i_rtl, q_rtl) in enumerate(samples):
        sin_v, _ = nco_model(phase, lut)
        if sin_v > 0:
            n_positive_sin_samples += 1
            if q_rtl < 0:
                n_negative_q += 1
        phase = (phase + PHASE_INC_TEST) & ((1 << PHASE_W) - 1)

    dut._log.info(f"Out of {n_positive_sin_samples} samples with NCO sin>0, "
                  f"{n_negative_q} had Q<0 (expected: all of them)")
    assert n_negative_q == n_positive_sin_samples, \
        f"Q sign convention WRONG: expected -sin, got +sin"


# ---- Test 3: channel independence ------------------------------------------

@cocotb.test()
async def test_channel_independence(dut):
    """DATA_A drives only the A outputs, DATA_B drives only the ref outputs."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())

    # Case 1: A active, B = 0  -> ref outputs must be 0
    dut.DATA_A.value = to_uint(5000, DATA_W)
    dut.DATA_B.value = 0
    await reset(dut)
    dut.DATA_A.value = to_uint(5000, DATA_W)
    dut.DATA_B.value = 0

    await wait_first_valid(dut)
    for _ in range(20):
        await RisingEdge(dut.clk)
        if dut.valid_out.value == 1:
            assert to_signed(dut.mixer_I_ref.value, OUT_W) == 0, \
                "I_ref must be 0 when DATA_B=0"
            assert to_signed(dut.mixer_Q_ref.value, OUT_W) == 0, \
                "Q_ref must be 0 when DATA_B=0"

    # Case 2: B active, A = 0  -> A outputs must be 0
    dut.DATA_A.value = 0
    dut.DATA_B.value = to_uint(-3000, DATA_W)
    # Let pipeline flush new inputs
    for _ in range(LATENCY + 2):
        await RisingEdge(dut.clk)

    for _ in range(20):
        await RisingEdge(dut.clk)
        if dut.valid_out.value == 1:
            assert to_signed(dut.mixer_I_A.value, OUT_W) == 0, \
                "I_A must be 0 when DATA_A=0"
            assert to_signed(dut.mixer_Q_A.value, OUT_W) == 0, \
                "Q_A must be 0 when DATA_A=0"

    dut._log.info("Channel independence verified (both directions)")


# ---- Test 4: lock-in magnitude conservation --------------------------------

@cocotb.test()
async def test_coherent_demod(dut):
    """
    Feed DATA_A = SCALE*cos(2*pi*k/N) (same freq as NCO).
    The vector (sum_I, sum_Q) over one full NCO period should have
    magnitude (N/2) * SCALE * NCO_AMP, INDEPENDENT of phase offset.
    """
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())

    SCALE = (1 << (DATA_W - 1)) - 1     # max 14-bit positive ~ 8191
    NCO_AMP = 32766                      # tbl[255]
    N = N_PERIOD

    # Pre-generate input sinusoid (need N + LATENCY samples for pipeline drain)
    k = np.arange(N + LATENCY + 5)
    data_a = np.round(SCALE * np.cos(2*np.pi * k / N)).astype(int)

    # Drive with sample 0 first, then advance
    dut.DATA_A.value = to_uint(int(data_a[0]), DATA_W)
    dut.DATA_B.value = 0
    await reset(dut)

    # Drive samples one per cycle
    sum_I = 0
    sum_Q = 0
    n_captured = 0
    drive_idx = 0

    while n_captured < N:
        dut.DATA_A.value = to_uint(int(data_a[drive_idx]), DATA_W)
        dut.DATA_B.value = 0
        await RisingEdge(dut.clk)
        drive_idx = min(drive_idx + 1, len(data_a) - 1)

        if dut.valid_out.value == 1:
            sum_I += to_signed(dut.mixer_I_A.value, OUT_W)
            sum_Q += to_signed(dut.mixer_Q_A.value, OUT_W)
            n_captured += 1

    # Use Python big-int squaring then float sqrt (sum^2 can overflow int64)
    magnitude = (sum_I * sum_I + sum_Q * sum_Q) ** 0.5
    expected  = (N / 2) * SCALE * NCO_AMP
    rel_err   = abs(magnitude - expected) / expected

    # arctan2 needs floats too
    phase_deg = np.degrees(np.arctan2(float(sum_Q), float(sum_I)))
    dut._log.info(
        f"Lock-in: sum_I={float(sum_I):+.3e}, sum_Q={float(sum_Q):+.3e}, "
        f"|sum|={magnitude:.3e}, expected={expected:.3e}, "
        f"phase=arctan2(Q,I)={phase_deg:+.2f} deg, "
        f"rel_err={rel_err*100:.3f}%"
    )

    # Allow ~2% due to NCO LUT quantization + amplitude rounding of input
    assert rel_err < 0.02, f"Coherent magnitude error {rel_err*100:.2f}% > 2%"
