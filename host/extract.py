#!/usr/bin/env python3
"""
Compute SNR for two raw ADC channels from a SignalTap capture:
    - DATA_A  (ADC 1)
    - DATA_B  (ADC 2)

Deliberately minimal: reads the raw two-channel data and computes SNR
via FFT (plus SINAD/THD/SFDR/ENOB).
No plots, no CORDIC/lock-in/delta-phase path.

The two conversion stages are kept separate:
    1. Normalization : raw counts -> volts at the ADC pin (set by the ADC
                       FSR). CORDIC/NCO gain lives in the lock-in magnitude
                       datapath, so it does not apply to these raw values.
    2. Calibration   : volts -> calibrated volts by dividing the constant
                       mag_divide_cal. Linear, so it does not change SNR.

Usage:
    python extract.py [csv_path]
If no path is given, INPUT_CSV below is used.
"""

from __future__ import annotations

import csv
import pathlib
import re
import sys
from typing import Dict, List, Optional, Tuple

import numpy as np


# ── Input ───────────────────────────────────────────────────────────────────
INPUT_CSV = "test.csv"

# ── Normalization (fixed by ADC hardware; leave alone for calibration) ─
ADC_BITS = 14
ADC_FULL_SCALE_VPP = 2.0          # AD9254 differential FSR (V p-p)

# ── Calibration (DIVISOR constant, separate from normalization) ──────────────────
# calibrated Vpp = normalized Vpp / mag_divide_cal.
#   1.0   = no calibration
#   1.414 = Wilkinson splitter compensation (-3 dB)
#   2.0   = 1:2 resistive divider compensation (-6 dB)
# Note: linear -> does not change SNR (dB), only scales Vpp.
MAG_DIVIDE_CAL = 1.0

# ── Analisis ──────────────────────────────────────────────────────────────────
DEFAULT_FS_HZ = 150_000_000.0     # used when there is no time column
TRANSIENT_SKIP_FRACTION = 0.05    # drop first 5% of samples (settling/reset)
FFT_WINDOW = "hann"
FFT_ZPF = 4                       # zero-padding factor

# Raw channel columns; aliases cover SignalTap/RTL naming variants.
CHANNELS = {
    "DATA_A": ("DATA_A", "data_a", "ADA_D"),
    "DATA_B": ("DATA_B", "data_b", "ADB_D"),
}

WINDOWS = {
    "rect": lambda n: np.ones(n),
    "hann": np.hanning,
    "hamming": np.hamming,
    "blackman": np.blackman,
}


# ── Parsing CSV SignalTap ─────────────────────────────────────────────────────
def parse_signaltap_csv(path: pathlib.Path) -> Tuple[List[str], List[List[str]]]:
    """Return (header, rows) from the SignalTap 'Data:' section."""
    lines = path.read_text(encoding="utf-8-sig").splitlines()

    data_idx = next(
        (i for i, ln in enumerate(lines) if ln.strip().startswith("Data:")), None
    )
    if data_idx is None or data_idx + 2 >= len(lines):
        raise ValueError("Could not find the SignalTap 'Data:' section.")

    header = next(csv.reader([lines[data_idx + 1]]))
    rows: List[List[str]] = []
    for line in lines[data_idx + 2:]:
        if not line.strip():
            continue
        row = next(csv.reader([line]))
        if len(row) < len(header):
            row += [""] * (len(header) - len(row))
        rows.append(row)
    return header, rows


def _norm(name: str) -> str:
    return re.sub(r"[^a-z0-9]+", "", name.lower())


def parse_int_cell(text: str) -> Optional[int]:
    """Parse one cell to int. Supports binary/decimal/hex and Verilog-style radix."""
    value = text.strip().lower().replace("_", "").replace(" ", "")
    if value == "" or "x" in value or "z" in value:
        return None

    value = re.sub(r"^\d+'", "'", value)            # strip width: 14'h.. -> 'h..
    if value[:2] in ("'h", "h'"):
        value = "0x" + value[2:]
    elif value[:2] in ("'b", "b'"):
        value = "0b" + value[2:]
    elif value[:2] in ("'d", "d'"):
        value = value[2:]

    try:
        if value.startswith("0b"):
            return int(value[2:], 2)
        if value.startswith("0x"):
            return int(value[2:], 16)
        if re.fullmatch(r"[01]+", value):
            return int(value, 2)
        if re.fullmatch(r"[0-9]+", value):
            return int(value, 10)
        if re.fullmatch(r"[0-9a-f]+", value):
            return int(value, 16)
    except ValueError:
        return None
    return None


def _unsigned_to_signed(value: int, width: int) -> int:
    sign_bit = 1 << (width - 1)
    return value - (1 << width) if value & sign_bit else value


def find_channel(header: List[str], aliases: Tuple[str, ...]):
    """Find the channel columns in the header. Return (kind, info) or None.

    Supports three SignalTap export shapes:
        - group   : DATA_A[13..0]              -> ("group", (idx, width))
        - scalar  : DATA_A                     -> ("scalar", idx)
        - bits    : DATA_A[13], ..., DATA_A[0] -> ("bits", {bit: idx})
    """
    targets = {_norm(a) for a in aliases}

    # 1) group column name[msb..lsb]
    group_pat = [
        re.compile(rf"^{re.escape(a)}\[(\d+)\.\.(\d+)\]$", re.IGNORECASE)
        for a in aliases
    ]
    for idx, col in enumerate(header):
        for pat in group_pat:
            m = pat.match(col.strip())
            if m:
                width = abs(int(m.group(1)) - int(m.group(2))) + 1
                return "group", (idx, width)

    # 2) scalar column
    for idx, col in enumerate(header):
        if _norm(col) in targets:
            return "scalar", idx

    # 3) separate bit columns name[i]
    bit_pat = [
        re.compile(rf"(?:^|\|){re.escape(a)}\[(\d+)\]$", re.IGNORECASE)
        for a in aliases
    ]
    bits: Dict[int, int] = {}
    for idx, col in enumerate(header):
        for pat in bit_pat:
            m = pat.search(col.strip())
            if m:
                bits[int(m.group(1))] = idx
                break
    if bits:
        return "bits", bits
    return None


def extract_samples(header: List[str], rows: List[List[str]],
                    aliases: Tuple[str, ...]) -> List[int]:
    """Return the signed-int sample series for one channel."""
    found = find_channel(header, aliases)
    if found is None:
        return []
    kind, info = found
    out: List[int] = []

    if kind == "group":
        idx, width = info
        for row in rows:
            v = parse_int_cell(row[idx])
            if v is not None and 0 <= v < (1 << width):
                out.append(_unsigned_to_signed(v, width))
    elif kind == "scalar":
        idx = info
        for row in rows:
            v = parse_int_cell(row[idx])
            if v is not None:
                out.append(int(v))
    else:  # bits
        bits: Dict[int, int] = info
        width = max(bits) + 1
        for row in rows:
            value, ok = 0, True
            for bit, col_idx in bits.items():
                b = parse_int_cell(row[col_idx])
                if b not in (0, 1):
                    ok = False
                    break
                value |= b << bit
            if ok:
                out.append(_unsigned_to_signed(value, width))
    return out


def has_time_column(header: List[str]) -> bool:
    if not header:
        return False
    first = header[0].strip().lower()
    return any(tok in first for tok in ("time", "index", "sample"))


def infer_fs(rows: List[List[str]]) -> Optional[float]:
    """Estimate fs from the time column (first column), if present and sane."""
    times: List[float] = []
    for row in rows:
        try:
            times.append(float(row[0]))
        except (ValueError, IndexError):
            continue
    if len(times) < 2:
        return None
    diffs = np.diff(np.asarray(times))
    diffs = diffs[diffs > 0]
    if diffs.size == 0:
        return None
    fs = 1.0 / float(np.mean(diffs))
    return fs if fs >= 1e3 else None


# Stage 1: Normalization (counts -> volts at the ADC pin)
def normalize_counts_to_volts(samples: List[int]) -> np.ndarray:
    full_scale = float(1 << (ADC_BITS - 1))
    return (np.asarray(samples, dtype=float) / full_scale) * (ADC_FULL_SCALE_VPP / 2.0)


# Stage 2: Calibration (divide by mag_divide_cal)
def apply_calibration(volts: np.ndarray) -> np.ndarray:
    divisor = MAG_DIVIDE_CAL if MAG_DIVIDE_CAL else 1.0
    return volts / divisor


# FFT-based SNR analysis
def parabolic_peak_interp(mag: np.ndarray, k: int) -> float:
    if k <= 0 or k >= len(mag) - 1:
        return 0.0
    a, b, c = mag[k - 1], mag[k], mag[k + 1]
    denom = a - 2 * b + c
    return 0.0 if denom == 0 else 0.5 * (a - c) / denom


def onesided_power_spectrum(x: np.ndarray, fs: float, window: str, zpf: int):
    n = len(x)
    x = x - np.mean(x)
    w = WINDOWS.get(window, np.hanning)(n)
    xw = x * w
    u = np.sum(w ** 2) / n
    nz = int(max(n, int(2 ** np.ceil(np.log2(n * zpf)))))
    x_fft = np.fft.rfft(xw, n=nz)
    p = np.abs(x_fft) ** 2 / (n * nz * u)
    if nz % 2 == 0:
        p[1:-1] *= 2.0
    else:
        p[1:] *= 2.0
    freqs = np.fft.rfftfreq(nz, 1.0 / fs)
    return freqs, p, nz


def compute_snr(volts: np.ndarray, fs: float) -> Optional[Dict[str, float]]:
    """SNR from the normalized voltage signal.

    Definition: SNR = 10*log10(P_fundamental / P_rest), where
        - P_fundamental = power in the main lobe around the peak,
        - P_rest        = all other power EXCEPT the DC region.
    Harmonics count as noise (conservative); for few-cycle captures they
    cannot be separated reliably, so THD is not claimed.
    Note: the dB value does not depend on fs (fs only labels the Hz axis).
    """
    x = np.asarray(volts, dtype=float)
    n = len(x)
    if n < 8:
        return None

    vpp_time = float(np.percentile(x, 99) - np.percentile(x, 1))
    freqs, p, nz = onesided_power_spectrum(x, fs, FFT_WINDOW, FFT_ZPF)
    bin_width = float(freqs[1] - freqs[0])

    # Half-width of the main lobe in zero-padded spectrum bins.
    lobe = max(2, int(np.ceil(2.0 * nz / n)))
    search_start = lobe + 1                      # skip DC + its lobe leakage

    peak_idx = int(np.argmax(p[search_start:]) + search_start)
    f0 = (peak_idx + parabolic_peak_interp(p, peak_idx)) * bin_width

    lo, hi = max(0, peak_idx - lobe), min(len(p) - 1, peak_idx + lobe)
    signal_power = float(np.sum(p[lo:hi + 1]))

    noise_mask = np.ones(len(p), dtype=bool)
    noise_mask[:search_start] = False           # drop the DC region
    noise_mask[lo:hi + 1] = False               # drop the fundamental main lobe
    noise_power = float(np.sum(p[noise_mask]))
    if noise_power <= 0:
        noise_power = 1e-20

    snr_db = 10.0 * np.log10(signal_power / noise_power)
    return {
        "freq_hz": f0,
        "vpp_norm": vpp_time,
        "vpp_calibrated": vpp_time / (MAG_DIVIDE_CAL if MAG_DIVIDE_CAL else 1.0),
        "snr_db": float(snr_db),
    }


# Reporting
def _fmt(v: Optional[float], d: int = 6) -> str:
    if v is None:
        return "N/A"
    if np.isinf(v):
        return "inf" if v > 0 else "-inf"
    return f"{v:.3f}" if abs(v) >= 1e6 else f"{v:.{d}f}"


def report(name: str, samples: List[int], res: Optional[Dict[str, float]]) -> None:
    print(f"\n{name}")
    print("-" * len(name))
    print(f"{'samples':18s}: {len(samples)}")
    if not samples:
        print("  (column not found / no data)")
        return
    if res is None:
        print("  (fewer than 8 samples, SNR not computed)")
        return
    print(f"{'freq_hz':18s}: {_fmt(res['freq_hz'], 3)} Hz")
    print(f"{'vpp (normalized)':18s}: {_fmt(res['vpp_norm'])} V")
    print(f"{'vpp (calibrated)':18s}: {_fmt(res['vpp_calibrated'])} V")
    print(f"{'SNR':18s}: {_fmt(res['snr_db'], 2)} dB")


def main() -> int:
    csv_path = sys.argv[1] if len(sys.argv) > 1 else INPUT_CSV
    path = pathlib.Path(csv_path)
    if not path.exists():
        print(f"File not found: {path}", file=sys.stderr)
        return 1

    try:
        header, rows = parse_signaltap_csv(path)
    except ValueError as exc:
        print(str(exc), file=sys.stderr)
        return 1

    fs = infer_fs(rows) if has_time_column(header) else None
    fs = fs if fs is not None else DEFAULT_FS_HZ

    data_a = extract_samples(header, rows, CHANNELS["DATA_A"])
    data_b = extract_samples(header, rows, CHANNELS["DATA_B"])

    if not data_a and not data_b:
        print("No DATA_A/DATA_B channel found. Columns in the CSV:",
              file=sys.stderr)
        for col in header:
            print(f"  {col}", file=sys.stderr)
        return 1

    # Drop the initial transient (settling/reset), then normalize -> SNR.
    def prep(samples: List[int]) -> Optional[Dict[str, float]]:
        if len(samples) < 8:
            return None
        skip = int(len(samples) * TRANSIENT_SKIP_FRACTION)
        volts = normalize_counts_to_volts(samples[skip:])
        return compute_snr(volts, fs)

    print("=" * 50)
    print("CONFIGURATION")
    print("=" * 50)
    print(f"{'file':18s}: {path.name}")
    print(f"{'rows':18s}: {len(rows)}")
    print(f"{'fs (used)':18s}: {_fmt(fs, 3)} Hz")
    print(f"{'transient skip':18s}: {TRANSIENT_SKIP_FRACTION * 100:.0f}%")
    print(f"{'mag_divide_cal':18s}: {MAG_DIVIDE_CAL}")

    report("DATA_A (ADC 1)", data_a, prep(data_a))
    report("DATA_B (ADC 2)", data_b, prep(data_b))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
