#!/usr/bin/env python3
"""
extract_stream.py - Post-process the CSV produced by dlia_w5500_host.py.

Input: the per-sample CSV written by dlia_w5500_host.py (--csv FILE), 13-column:

    sample_n,
    mag_body, vpp_body_V, vrms_body_V, phase_body_rad, phase_body_deg,
    mag_ref,  vpp_ref_V,  vrms_ref_V,  phase_ref_rad,  phase_ref_deg,
    delta_phase_rad, delta_phase_deg

Output (printed + optional 1-row summary CSV):

    BODY  : mag mean/std, Vpp mean/std, SNR(Vpp)
    REF   : same as BODY
    DELTA : phase mean/std/min/max, phase noise floor (deg rms)

    Per-channel ABSOLUTE phase is intentionally not reported: with the NCO not
    locked to the input it just rotates 360 deg (drift, not noise). Only the
    differential delta_phase is meaningful, and that common-mode rotation
    cancels in it.

    Run this on each capture; for the SNR-vs-ACCUM_LEN sweep, collect one CSV
    per ACCUM_LEN build and read the SNR / phase noise floor off each run.

Companion to extract.py, which parses raw SignalTap CSV (ADC counts + CORDIC
fields) and runs FFT-based SNR / ENOB. The stream CSV has no raw ADC, so there
is no FFT/ENOB section here.

Usage:
    py -3 extract_stream.py [stream.csv] [out_summary.csv]
    (or edit INPUT_CSV below)
"""

from __future__ import annotations

import csv
import math
import pathlib
import sys
from typing import Dict, Iterable, List, Optional, Tuple

import numpy as np

import w5500_stream as w   # for the shared CSV column names (single source of truth)


# ── User config ────────────────────────────────────────────────────────────
INPUT_CSV = "0.csv"          # read next to THIS script (program_1 folder),
                                   # same name/place dlia_w5500_collect.py writes
OUTPUT_SUMMARY_CSV = r""           # set to a path to write a 1-row summary

# Drop first fraction as transient (startup / lock-in settling).
TRANSIENT_SKIP_FRACTION = 0.05

# Column names come from w5500_stream.py (the SAME constants the collector and
# live host write), so reader and writer can never drift. Edit them there.
# We only use mag, Vpp and the differential delta_phase. Per-channel ABSOLUTE
# phase columns exist in the CSV but are deliberately NOT analysed (see below).
COL_SAMPLE     = w.CSV_COL_SAMPLE
COL_MAG_BODY   = w.CSV_COL_MAG_BODY
COL_VPP_BODY   = w.CSV_COL_VPP_BODY
COL_MAG_REF    = w.CSV_COL_MAG_REF
COL_VPP_REF    = w.CSV_COL_VPP_REF
COL_DELTA_DEG  = w.CSV_COL_DELTA_DEG


# ── CSV loader ─────────────────────────────────────────────────────────────
def load_stream_csv(path: pathlib.Path) -> Dict[str, np.ndarray]:
    """Read the dlia_w5500_host CSV into column arrays. Rejects rows where any
    numeric cell fails to parse (keeps statistics honest)."""
    with path.open("r", encoding="utf-8-sig", newline="") as f:
        reader = csv.DictReader(f)
        if reader.fieldnames is None:
            raise ValueError(f"{path} has no header row.")
        required = {
            COL_SAMPLE, COL_MAG_BODY, COL_VPP_BODY,
            COL_MAG_REF, COL_VPP_REF, COL_DELTA_DEG,
        }
        missing = required - set(reader.fieldnames)
        if missing:
            raise ValueError(
                f"{path} is missing required columns: {sorted(missing)}\n"
                f"This file is not from dlia_w5500_collect.py. Re-collect with it.\n"
                f"Header found: {reader.fieldnames}"
            )

        cols: Dict[str, List[float]] = {name: [] for name in reader.fieldnames}
        n_bad = 0
        for row in reader:
            try:
                parsed = {k: float(row[k]) for k in reader.fieldnames}
            except (TypeError, ValueError):
                n_bad += 1
                continue
            for k, v in parsed.items():
                cols[k].append(v)

    if n_bad:
        print(f"[extract_stream] skipped {n_bad} unparseable rows", file=sys.stderr)

    return {k: np.asarray(v, dtype=float) for k, v in cols.items()}


# ── Stats helpers (same definitions as extract.py for comparability) ───────
def compute_snr_metrics(values: np.ndarray) -> Dict[str, Optional[float]]:
    """SNR = 20*log10(|mean|/std) on a per-sample series of a DC-after-demod
    quantity (lock-in Vpp output for a stable input)."""
    arr = values[np.isfinite(values)]
    n = int(arr.size)
    if n < 2:
        return {"n": n, "mean": None, "std": None, "snr_db": None}
    mean = float(np.mean(arr))
    std  = float(np.std(arr, ddof=1))
    snr_db = (float(20.0 * np.log10(abs(mean) / std))
              if std > 0 and mean != 0 else None)
    return {"n": n, "mean": mean, "std": std, "snr_db": snr_db}


def basic_stats(values: np.ndarray) -> Dict[str, Optional[float]]:
    arr = values[np.isfinite(values)]
    n = int(arr.size)
    if n == 0:
        return {"n": 0, "mean": None, "std": None, "min": None, "max": None}
    return {
        "n":    n,
        "mean": float(np.mean(arr)),
        "std":  float(np.std(arr, ddof=1)) if n >= 2 else 0.0,
        "min":  float(np.min(arr)),
        "max":  float(np.max(arr)),
    }


def circular_phase_stats_deg(phase_deg: np.ndarray) -> Dict[str, Optional[float]]:
    """Mean/std robust to wrap at +/-180 deg. Uses complex averaging so a noisy
    phase straddling the boundary doesn't get a bogus mean of ~0 deg."""
    arr = phase_deg[np.isfinite(phase_deg)]
    n = int(arr.size)
    if n == 0:
        return {"n": 0, "mean": None, "std": None, "min": None, "max": None}
    rad = np.deg2rad(arr)
    z = np.exp(1j * rad)
    mean_rad = float(np.angle(np.mean(z)))
    # Wrap each sample into [mean - pi, mean + pi) for std/min/max so a tiny
    # spread near the wrap point isn't reported as ~360 deg.
    residual = np.mod(rad - mean_rad + math.pi, 2 * math.pi) - math.pi
    residual_deg = np.rad2deg(residual)
    return {
        "n":    n,
        "mean": float(np.rad2deg(mean_rad)),
        "std":  float(np.std(residual_deg, ddof=1)) if n >= 2 else 0.0,
        "min":  float(np.rad2deg(mean_rad) + np.min(residual_deg)),
        "max":  float(np.rad2deg(mean_rad) + np.max(residual_deg)),
    }


# ── Per-channel / delta summaries ──────────────────────────────────────────
def summarize_channel(label: str,
                      mag: np.ndarray,
                      vpp: np.ndarray) -> Dict[str, Optional[float]]:
    """Per-channel magnitude / Vpp stats.

    Per-channel ABSOLUTE phase is intentionally NOT computed. With the NCO not
    locked to the input, each channel's phase rotates through 360 deg over the
    capture (drift, not noise), so its mean/std are meaningless (std approaches
    the ~104 deg of a uniform circle). The only valid phase quantity is the
    DIFFERENTIAL delta_phase, where that common-mode rotation cancels -- see
    summarize_delta().
    """
    vpp_snr = compute_snr_metrics(vpp)
    mag_b   = basic_stats(mag)
    return {
        "label":      label,
        "n_samples":  vpp_snr["n"],
        "mag_mean":   mag_b["mean"],
        "mag_std":    mag_b["std"],
        "vpp_mean":   vpp_snr["mean"],
        "vpp_std":    vpp_snr["std"],
        "vpp_snr_db": vpp_snr["snr_db"],
    }


def summarize_delta(delta_deg: np.ndarray) -> Dict[str, Optional[float]]:
    ph = circular_phase_stats_deg(delta_deg)
    return {
        "n_samples":           ph["n"],
        "delta_mean_deg":      ph["mean"],
        "delta_std_deg":       ph["std"],
        "delta_min_deg":       ph["min"],
        "delta_max_deg":       ph["max"],
        "phase_noise_rms_deg": ph["std"],
    }


# ── Printing ───────────────────────────────────────────────────────────────
def format_value(value: Optional[float], digits: int = 6) -> str:
    if value is None:
        return "N/A"
    if isinstance(value, float) and (math.isinf(value) or math.isnan(value)):
        return "inf" if value > 0 else ("-inf" if value < 0 else "nan")
    if abs(value) >= 1e6:
        return f"{value:.3f}"
    return f"{value:.{digits}f}"


def print_summary(title: str, items: Iterable[Tuple[str, Optional[float], str]]) -> None:
    print(f"\n{title}")
    print("-" * len(title))
    for label, value, unit in items:
        suffix = f" {unit}" if unit else ""
        print(f"{label:24s}: {format_value(value)}{suffix}")


# ── Main ───────────────────────────────────────────────────────────────────
def main(argv: List[str]) -> int:
    in_path = pathlib.Path(argv[1]) if len(argv) > 1 else pathlib.Path(INPUT_CSV)
    if not in_path.is_absolute():
        in_path = pathlib.Path(__file__).resolve().parent / in_path
    out_summary = (pathlib.Path(argv[2]) if len(argv) > 2
                   else (pathlib.Path(OUTPUT_SUMMARY_CSV) if OUTPUT_SUMMARY_CSV else None))

    if not in_path.exists():
        print(f"Input CSV not found: {in_path}", file=sys.stderr)
        return 1

    try:
        cols = load_stream_csv(in_path)
    except ValueError as exc:
        print(str(exc), file=sys.stderr)
        return 1

    n_total = cols[COL_SAMPLE].size
    if n_total == 0:
        print("CSV contains zero data rows.", file=sys.stderr)
        return 1

    skip_n = int(n_total * TRANSIENT_SKIP_FRACTION)

    def trim(name: str) -> np.ndarray:
        return cols[name][skip_n:]

    body = summarize_channel("BODY", mag=trim(COL_MAG_BODY), vpp=trim(COL_VPP_BODY))
    ref  = summarize_channel("REF",  mag=trim(COL_MAG_REF),  vpp=trim(COL_VPP_REF))
    delta = summarize_delta(trim(COL_DELTA_DEG))

    print()
    print("=" * 60)
    print("DLIA STREAM EXTRACT")
    print("=" * 60)
    print(f"{'Input file':24s}: {in_path}")
    print(f"{'Total rows in CSV':24s}: {n_total}")
    print(f"{'Transient skip':24s}: {skip_n} ({TRANSIENT_SKIP_FRACTION*100:.1f}%)")
    print(f"{'Rows used for stats':24s}: {n_total - skip_n}")

    print_summary(
        "BODY channel (lock-in)",
        (
            ("samples",         float(body["n_samples"]), "count"),
            ("mag_mean",        body["mag_mean"], ""),
            ("mag_std",         body["mag_std"],  ""),
            ("vpp_mean",        body["vpp_mean"], "V"),
            ("vpp_std (noise)", body["vpp_std"],  "V rms"),
            ("SNR (Vpp)",       body["vpp_snr_db"], "dB"),
        ),
    )
    print_summary(
        "REF channel (lock-in)",
        (
            ("samples",         float(ref["n_samples"]), "count"),
            ("mag_mean",        ref["mag_mean"], ""),
            ("mag_std",         ref["mag_std"],  ""),
            ("vpp_mean",        ref["vpp_mean"], "V"),
            ("vpp_std (noise)", ref["vpp_std"],  "V rms"),
            ("SNR (Vpp)",       ref["vpp_snr_db"], "dB"),
        ),
    )
    print_summary(
        "DELTA PHASE (body - ref)",
        (
            ("samples",           float(delta["n_samples"]), "count"),
            ("delta_mean",        delta["delta_mean_deg"],   "deg"),
            ("delta_std (noise)", delta["delta_std_deg"],    "deg rms"),
            ("delta_min",         delta["delta_min_deg"],    "deg"),
            ("delta_max",         delta["delta_max_deg"],    "deg"),
            ("phase_noise_floor", delta["phase_noise_rms_deg"], "deg rms"),
        ),
    )

    if out_summary is not None:
        summary_row = {
            "input_file":            str(in_path),
            "n_total":               n_total,
            "n_stat":                n_total - skip_n,
            "transient_skip_frac":   TRANSIENT_SKIP_FRACTION,
            "body_mag_mean":         body["mag_mean"],
            "body_mag_std":          body["mag_std"],
            "body_vpp_mean_V":       body["vpp_mean"],
            "body_vpp_std_V":        body["vpp_std"],
            "body_snr_db":           body["vpp_snr_db"],
            "ref_mag_mean":          ref["mag_mean"],
            "ref_mag_std":           ref["mag_std"],
            "ref_vpp_mean_V":        ref["vpp_mean"],
            "ref_vpp_std_V":         ref["vpp_std"],
            "ref_snr_db":            ref["vpp_snr_db"],
            "delta_mean_deg":        delta["delta_mean_deg"],
            "delta_std_deg":         delta["delta_std_deg"],
            "delta_min_deg":         delta["delta_min_deg"],
            "delta_max_deg":         delta["delta_max_deg"],
            "phase_noise_floor_deg": delta["phase_noise_rms_deg"],
        }
        with out_summary.open("w", newline="", encoding="utf-8") as f:
            writer = csv.DictWriter(f, fieldnames=list(summary_row.keys()))
            writer.writeheader()
            writer.writerow(summary_row)
        print(f"\nWrote 1-row summary to {out_summary}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
