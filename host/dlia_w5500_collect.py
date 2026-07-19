#!/usr/bin/env python3
"""
dlia_w5500_collect.py - One-shot data collector for the FPGA W5500 stream.

Run it and it does exactly one thing: connect to the FPGA, collect N_SAMPLES
samples, save them to a single CSV, and exit. No live view, no plot, no flags.

  - Want a real-time view?            use dlia_w5500_host.py
  - Want to gather a dataset to CSV?  use this.

Edit the CONFIG block below (how many samples, output filename, calibration),
then just run:

    py -3 dlia_w5500_collect.py

The CSV it writes is the same 13-column format dlia_w5500_host.py uses, so
extract_stream.py can post-process it directly.

NETWORK
    The FPGA defaults to  192.168.1.100:5000  ->  192.168.1.10:5000
    This host must be reachable at 192.168.1.10 and listening on TCP 5000
    BEFORE the FPGA issues CONNECT.
"""

import pathlib
import sys
import time

import w5500_stream as w


# ═══════════════════════════════ CONFIG ════════════════════════════════════
# Change these and re-run. Nothing else needs editing.
N_SAMPLES   = 200_000          # how many samples to collect, then stop & save
OUTPUT_CSV  = "0.csv"    # saved next to THIS script (the program_1 folder),
                              # regardless of your terminal cwd. extract_stream.py
                              # reads the same name from the same folder.

HOST        = "0.0.0.0"        # bind address (0.0.0.0 = all interfaces)
PORT        = 5000             # TCP port the FPGA connects to

# ── Calibration (per-channel) — same meaning as dlia_w5500_host.py ──────────
ADC_VREF_PP     = 2.0          # ADC full-scale peak-to-peak (V). AD9226 +/-1 V -> 2.0
MAG_DIVIDE_BODY = 1.85      # body channel gain (magnitude divided by this; 1.0 = off)
MAG_DIVIDE_REF  = 1.8      # ref channel gain (measure separately; not necessarily equal to body)
# ════════════════════════════════════════════════════════════════════════════

CSV_HEADER = w.CSV_HEADER   # single source of truth (matches extract_stream.py)


def main() -> int:
    # Per-channel calibration (DSP constants shared inside Calibration).
    cal_b = w.Calibration(adc_vref_pp=ADC_VREF_PP, mag_scale=1.0 / MAG_DIVIDE_BODY)
    cal_r = w.Calibration(adc_vref_pp=ADC_VREF_PP, mag_scale=1.0 / MAG_DIVIDE_REF)
    ps, p2d       = w.PHASE_SCALE, w.PHASE_TO_DEG
    vpp_b, vrms_b = cal_b.mag_to_vpp, cal_b.mag_to_vrms
    vpp_r, vrms_r = cal_r.mag_to_vpp, cal_r.mag_to_vrms

    # Resolve OUTPUT_CSV next to this script (program_1) unless it's absolute,
    # so the file lands in a known place no matter where you run Python from.
    out_path = pathlib.Path(OUTPUT_CSV)
    if not out_path.is_absolute():
        out_path = pathlib.Path(__file__).resolve().parent / out_path

    csv_f = open(out_path, 'w', newline='', buffering=1 << 20)
    csv_f.write(CSV_HEADER)
    csv_buf: list[str] = []
    FLUSH_AT = 4000
    t0 = time.time()

    def on_record(n, rec):
        mb, pb, mr, pr, dp = rec
        csv_buf.append(
            f"{n},{mb},{mb*vpp_b:.11g},{mb*vrms_b:.11g},{pb*ps:.11g},{pb*p2d:.11g},"
            f"{mr},{mr*vpp_r:.11g},{mr*vrms_r:.11g},{pr*ps:.11g},{pr*p2d:.11g},"
            f"{dp*ps:.11g},{dp*p2d:.11g}\r\n")
        if len(csv_buf) >= FLUSH_AT:
            csv_f.write(''.join(csv_buf))
            csv_buf.clear()

    def on_window(s):
        if s.get('idle'):
            return
        pct = 100.0 * s['samples_conn'] / N_SAMPLES if N_SAMPLES else 0.0
        print(f"[collect] {s['samples_conn']:>10}/{N_SAMPLES} "
              f"({pct:5.1f}%)  {s['avg_ksps']:6.1f} kSPS", flush=True)

    srv = w.StreamServer(host=HOST, port=PORT)
    print(f"[collect] collecting {N_SAMPLES} samples -> {out_path}")
    try:
        srv.serve(on_record=on_record, on_window=on_window, max_samples=N_SAMPLES)
    except KeyboardInterrupt:
        print(f"[collect] interrupted at {srv.samples} samples", flush=True)
    except PermissionError as e:
        path = getattr(e, 'filename', out_path) or '<unknown>'
        print(f"[collect] cannot open '{path}': {e.strerror or 'permission denied'} "
              f"(is it open in Excel?)", file=sys.stderr)
        return 1
    except OSError as e:
        print(f"[collect] socket error: {e}", file=sys.stderr)
        return 1
    finally:
        if csv_buf:
            csv_f.write(''.join(csv_buf))
            csv_buf.clear()
        csv_f.close()

    dt = time.time() - t0
    print(f"[collect] done: {srv.samples} samples in {dt:.1f} s -> {out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
