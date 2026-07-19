"""
cocotb regression for the PRODUCTION my_nco.v (mirror-FIX integrated).

Built with DITHER_EN=0 (see runner.py) so behaviour is deterministic and the
mirror fix can be checked bit-exactly. The dither path (DITHER_EN=1, production
default) and its SFDR gain are proven in cocotb_tests/my_nco_dither and
cocotb_tests/my_nco_fixed.

What the FIX changes vs the old NCO:
  - cardinal points now exactly +/-32767 (were 32766)
  - error vs ideal sine collapses from ~201 LSB to ~1 LSB
"""
from pathlib import Path

import cocotb
from cocotb.triggers import RisingEdge, Timer
from cocotb.clock import Clock
import numpy as np


PHASE_W = 32
OUT_W   = 16
TBL_W   = 8
FULL    = 1 << (OUT_W - 1)
MAXV    = FULL - 1                 # 32767
LATENCY = 3

LUT_PATH = Path(__file__).resolve().parent / "nco_lut.hex"


# ---- Python model of the FIXED NCO (mirror = 256-idx, saturate at idx=0) ----

def load_lut(path=LUT_PATH):
    vals = []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("//"):
                continue
            v = int(line, 16)
            if v & (1 << (OUT_W - 1)):
                v -= 1 << OUT_W
            vals.append(v)
    return vals


def nco_model(phase_acc, lut):
    """Bit-exact model of the FIXED my_nco (no dither)."""
    quad = (phase_acc >> (PHASE_W - 2)) & 0b11
    idx  = (phase_acc >> (PHASE_W - 2 - TBL_W)) & ((1 << TBL_W) - 1)
    mir  = (-idx) & ((1 << TBL_W) - 1)        # 256-idx for idx>=1, 0 at idx=0
    sat  = (idx == 0)

    def rd(addr, saturate):
        return MAXV if saturate else lut[addr]

    if   quad == 0b00: sv, cv, ns, nc = rd(idx, 0),   rd(mir, sat), 0, 0
    elif quad == 0b01: sv, cv, ns, nc = rd(mir, sat), rd(idx, 0),   0, 1
    elif quad == 0b10: sv, cv, ns, nc = rd(idx, 0),   rd(mir, sat), 1, 1
    else:              sv, cv, ns, nc = rd(mir, sat), rd(idx, 0),   1, 0
    return (-sv if ns else sv), (-cv if nc else cv)


# ---- helpers ---------------------------------------------------------------

def to_signed(val, width=OUT_W):
    val = int(val)
    if val & (1 << (width - 1)):
        val -= 1 << width
    return val


async def after_edge(dut):
    await RisingEdge(dut.clk)
    await Timer(1, unit="ps")


async def reset(dut, cycles=5):
    dut.reset_n.value   = 0
    dut.clken.value     = 0
    dut.phi_inc_i.value = 0
    for _ in range(cycles):
        await RisingEdge(dut.clk)
    dut.reset_n.value = 1
    await after_edge(dut)


async def collect(dut, phi_inc, n, want_cos=False):
    dut.phi_inc_i.value = phi_inc
    dut.clken.value     = 1
    for _ in range(LATENCY + 2):
        await after_edge(dut)
        if dut.out_valid.value == 1:
            break
    sins = [to_signed(dut.fsin_o.value)]
    coss = [to_signed(dut.fcos_o.value)]
    while len(sins) < n:
        await after_edge(dut)
        if dut.out_valid.value == 1:
            sins.append(to_signed(dut.fsin_o.value))
            coss.append(to_signed(dut.fcos_o.value))
    return (np.array(sins), np.array(coss)) if want_cos else np.array(sins)


# ---- Test 1: DC, cardinal cosine now full-scale ----------------------------

@cocotb.test()
async def test_dc(dut):
    """phi_inc=0 -> sin=0, cos = MAX (32767) thanks to the mirror fix."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)

    sins, coss = await collect(dut, 0, 8, want_cos=True)
    dut._log.info(f"DC: sin={sins.tolist()}  cos={coss.tolist()}")
    assert (sins == 0).all(),    f"expected sin=0, got {sins.tolist()}"
    assert (coss == MAXV).all(), f"expected cos={MAXV} (fixed), got {coss.tolist()}"


# ---- Test 2: cardinal points exact -----------------------------------------

@cocotb.test()
async def test_quadrants(dut):
    """phi_inc=2^30 -> cardinal points must be exactly 0 / +/-32767."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)

    sins, coss = await collect(dut, 1 << (PHASE_W - 2), 8, want_cos=True)
    mags = set(np.abs(np.concatenate([sins, coss])).astype(int).tolist())
    dut._log.info(f"cardinal sin={sins.astype(int).tolist()}")
    dut._log.info(f"cardinal cos={coss.astype(int).tolist()}")
    assert mags <= {0, MAXV}, f"cardinals not exact (got {mags}); fix not active?"
    assert MAXV in mags,      "expected full-scale 32767 at cardinals"


# ---- Test 3: full period — bit-exact + tiny error vs ideal -----------------

@cocotb.test()
async def test_full_period(dut):
    """1024 samples/period: bit-exact vs fixed model AND ~1 LSB vs ideal."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)

    N = 1024
    phi_inc = (1 << PHASE_W) // N        # 2^22 -> exact LUT points, no truncation

    sins = await collect(dut, phi_inc, N)

    # (a) bit-exact vs fixed Python model
    lut = load_lut()
    phase = 0
    ref = []
    for _ in range(N):
        s, _ = nco_model(phase, lut)
        ref.append(s)
        phase = (phase + phi_inc) & ((1 << PHASE_W) - 1)
    assert np.array_equal(sins, np.array(ref)), "RTL != fixed model"
    dut._log.info("[a] RTL == fixed model: bit-exact for 1024 samples")

    # (b) error vs ideal sine — should now be a couple of LSB (was ~201!)
    k = np.arange(N)
    ideal = np.round(np.sin(2*np.pi*k/N) * (FULL - 1)).astype(int)
    err = np.abs(sins - ideal)
    dut._log.info(f"[b] error vs ideal: max={err.max()} LSB, mean={err.mean():.2f} "
                  f"(old ~idx version was 201 LSB)")
    assert err.max() <= 4, f"error vs ideal {err.max()} LSB too high; fix not active?"

    # (c) SFDR sanity (coherent, no window) — fix removes the 3rd harmonic
    x = sins - sins.mean()
    X = np.abs(np.fft.rfft(x)); X[0] = 0
    fund = int(np.argmax(X))
    spurs = X.copy(); spurs[max(0,fund-2):fund+3] = 0
    sfdr = 20*np.log10(X[fund] / spurs.max())
    dut._log.info(f"[c] SFDR = {sfdr:.1f} dB (old ~idx version: ~54 dB)")
    assert sfdr > 70, f"SFDR {sfdr:.1f} dB lower than expected after fix"


# ---- Test 4: clken gating (unchanged timing) -------------------------------

@cocotb.test()
async def test_clken_gating(dut):
    """Pipeline must freeze and out_valid drop when clken=0."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    await reset(dut)

    dut.phi_inc_i.value = 1 << 22
    dut.clken.value     = 1
    for _ in range(LATENCY + 2):
        await after_edge(dut)
    assert dut.out_valid.value == 1, "out_valid should be HIGH while clken=1"

    dut.clken.value = 0
    for _ in range(LATENCY + 2):
        await after_edge(dut)
    assert dut.out_valid.value == 0, "out_valid should drop after clken=0"

    frozen = to_signed(dut.fsin_o.value)
    for _ in range(8):
        await after_edge(dut)
        assert to_signed(dut.fsin_o.value) == frozen, "fsin_o must be frozen when clken=0"
    dut._log.info(f"clken gating OK: fsin_o frozen at {frozen}")
