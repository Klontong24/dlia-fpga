"""
cocotb testbench for cordic_iq.v

DUT: vectoring CORDIC, input I/Q -> output magnitude + phase
     - magnitude : unsigned, scaled by K_GAIN ~= 1.6468 (CORDIC processing gain)
     - phase     : signed Q1.31 of pi, i.e. value/2^31 = theta/pi
     - latency   : STAGES + 2 = 18 cycles
     - throughput: 1 sample/clock (pipelined)

Tests:
  1. test_zero_input     - sanity: 0 in -> 0 out
  2. test_cardinal_points - 5 known angles
  3. test_full_sweep      - 256-point sweep, pipelined back-to-back
"""
import cocotb
from cocotb.triggers import RisingEdge
from cocotb.clock import Clock
import numpy as np


# ---- DUT parameters (must match cordic_iq.v) -------------------------------
STAGES = 16
WIDTH  = 32
K_GAIN = 1.6467602581210656     # prod(sqrt(1 + 2^-2i)), i=0..STAGES-1


# ---- Helpers ---------------------------------------------------------------

def to_signed(val, width=WIDTH):
    """Raw bus integer -> Python signed int."""
    val = int(val)
    if val & (1 << (width - 1)):
        val -= 1 << width
    return val


def to_uint(val, width=WIDTH):
    """Python int (maybe negative) -> raw bus integer."""
    return int(val) & ((1 << width) - 1)


def phase_code_to_rad(phase_signed):
    """Decode phase: signed value / 2^31 = theta / pi  ->  theta in rad."""
    return phase_signed * np.pi / (1 << (WIDTH - 1))


async def reset(dut, cycles=5):
    """Hold rst_n low for `cycles` clocks, then release."""
    dut.rst_n.value    = 0
    dut.valid_in.value = 0
    dut.i_in.value     = 0
    dut.q_in.value     = 0
    for _ in range(cycles):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    await RisingEdge(dut.clk)


async def wait_for_valid(dut, timeout=STAGES + 10):
    """Wait until valid_out=1, fail if it never fires."""
    for _ in range(timeout):
        await RisingEdge(dut.clk)
        if dut.valid_out.value == 1:
            return
    raise TimeoutError(f"valid_out did not assert within {timeout} cycles")


# ---- Test 1: zero input ----------------------------------------------------

@cocotb.test()
async def test_zero_input(dut):
    """Sanity: I=0, Q=0 -> magnitude=0."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)

    dut.i_in.value     = 0
    dut.q_in.value     = 0
    dut.valid_in.value = 1
    await RisingEdge(dut.clk)
    dut.valid_in.value = 0

    await wait_for_valid(dut)

    mag = int(dut.magnitude.value)
    ph  = to_signed(dut.phase.value)
    dut._log.info(f"Zero input  ->  mag={mag}, phase_raw={ph}")
    assert mag == 0, f"Expected magnitude=0, got {mag}"


# ---- Test 2: cardinal angles -----------------------------------------------

@cocotb.test()
async def test_cardinal_points(dut):
    """Check 5 known angles around the unit circle."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)

    # Amplitude well below 2^31 to avoid signed overflow inside the pipeline.
    A = 1 << 28        # ~= 2.68e8

    cases = [
        # (i,    q,    expected_phase_rad,  label              )
        ( A,    0,    0.0,                  "+X       (   0 deg)"),
        ( 0,    A,    np.pi/2,              "+Y       ( +90 deg)"),
        ( 0,   -A,   -np.pi/2,              "-Y       ( -90 deg)"),
        ( A,    A,    np.pi/4,              "+X+Y     ( +45 deg)"),
        (-A,    0,    np.pi,                "-X       (+180 deg)"),
    ]

    for i_val, q_val, exp_phase, label in cases:
        dut.i_in.value     = to_uint(i_val)
        dut.q_in.value     = to_uint(q_val)
        dut.valid_in.value = 1
        await RisingEdge(dut.clk)
        dut.valid_in.value = 0

        await wait_for_valid(dut)

        mag_raw   = int(dut.magnitude.value)
        phase_raw = to_signed(dut.phase.value)
        phase_rad = phase_code_to_rad(phase_raw)

        exp_mag = np.hypot(i_val, q_val) * K_GAIN
        mag_err = abs(mag_raw - exp_mag) / max(exp_mag, 1)
        # Wrap phase difference to [-pi, +pi]
        phase_err = np.angle(np.exp(1j * (phase_rad - exp_phase)))

        dut._log.info(
            f"{label}: "
            f"mag={mag_raw:11d} (exp {exp_mag:11.0f}, err {mag_err*100:6.3f}%)  "
            f"phase={np.degrees(phase_rad):+8.3f} deg "
            f"(exp {np.degrees(exp_phase):+8.3f} deg, err {np.degrees(abs(phase_err)):.4f} deg)"
        )

        assert mag_err < 0.005,       f"{label}: mag err {mag_err*100:.2f}% > 0.5%"
        assert abs(phase_err) < 1e-3, f"{label}: phase err {np.degrees(abs(phase_err)):.3f} deg too high"

        # Flush a few cycles between cases
        for _ in range(3):
            await RisingEdge(dut.clk)


# ---- Test 3: full sweep (pipelined throughput) -----------------------------

@cocotb.test()
async def test_full_sweep(dut):
    """Drive 256 angles back-to-back, monitor output, compare to NumPy."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)

    N = 256
    A = 1 << 28
    angles = np.linspace(-np.pi, np.pi, N, endpoint=False)
    i_vals = (A * np.cos(angles)).astype(np.int64)
    q_vals = (A * np.sin(angles)).astype(np.int64)

    captured_mag   = []
    captured_phase = []

    async def driver():
        for k in range(N):
            dut.i_in.value     = to_uint(int(i_vals[k]))
            dut.q_in.value     = to_uint(int(q_vals[k]))
            dut.valid_in.value = 1
            await RisingEdge(dut.clk)
        dut.valid_in.value = 0

    async def monitor():
        # Pipeline latency + N samples + slack
        for _ in range(N + STAGES + 20):
            await RisingEdge(dut.clk)
            if dut.valid_out.value == 1:
                captured_mag.append(int(dut.magnitude.value))
                captured_phase.append(to_signed(dut.phase.value))
                if len(captured_mag) == N:
                    return

    d = cocotb.start_soon(driver())
    m = cocotb.start_soon(monitor())
    await d
    await m

    assert len(captured_mag) == N, f"Expected {N} samples, captured {len(captured_mag)}"

    actual_mag   = np.array(captured_mag, dtype=float)
    actual_phase = np.array([phase_code_to_rad(p) for p in captured_phase])

    expected_mag   = np.hypot(i_vals, q_vals) * K_GAIN
    expected_phase = angles

    mag_rel    = np.abs(actual_mag - expected_mag) / expected_mag
    phase_diff = np.angle(np.exp(1j * (actual_phase - expected_phase)))   # wrap

    dut._log.info(
        f"Sweep N={N}: "
        f"mag max rel err = {mag_rel.max()*100:.4f} %, "
        f"phase max abs err = {np.degrees(np.abs(phase_diff).max()):.4f} deg"
    )

    assert mag_rel.max() < 0.005, \
        f"Magnitude error too high: {mag_rel.max()*100:.3f}%"
    assert np.abs(phase_diff).max() < np.radians(0.05), \
        f"Phase error too high: {np.degrees(np.abs(phase_diff).max()):.4f} deg"
