#!/usr/bin/env python3
"""
dlia_w5500_host.py - Host receiver for the FPGA's W5500 stream (turn-key).

Thin CLI over w5500_stream.py. Single command: connects and prints a live
numeric readout of Vpp_body, Vpp_ref, phase_body, phase_ref, delta_phase. The wire
format and the hardware-locked calibration live in w5500_stream.py (shared with
dlia_w5500_collect.py) so the host tools cannot drift apart.

Edit the USER CALIBRATION block below to match your analog front-end.

NETWORK
    The FPGA defaults to  192.168.1.100:5000  ->  192.168.1.10:5000
    This host must (1) be reachable at 192.168.1.10 and (2) be listening on TCP
    5000 BEFORE the FPGA issues CONNECT.

USAGE
    python dlia_w5500_host.py                       # connect, live numeric readout
    python dlia_w5500_host.py --csv stream.csv      # also log every sample
    python dlia_w5500_host.py --max-samples 100000  # stop after N
"""

import argparse
import sys

import w5500_stream as w

# ═══════════════════════════ USER CALIBRATION ══════════════════════════════
# Edit these to match your analog front-end. (The hardware-locked constants
# live in w5500_stream.py's Calibration class.)
ADC_VREF_PP = 2.0     # ADC full-scale peak-to-peak (V). AD9226 +/-1 V -> 2.0.
# Per-channel gain (each channel's hardware path differs). Each number is the
# factor the magnitude is DIVIDED by (1.0 = off).
# Take it from each channel's linearity-test slope (mag vs scope Vpp).
MAG_DIVIDE_BODY = 1.53   # body channel
MAG_DIVIDE_REF  = 1.51   # ref channel (measure separately)
SHOW_LIVE   = True    # Live numeric readout (Vpp_body, Vpp_ref, delta_phase). False = quiet.
# ════════════════════════════════════════════════════════════════════════════

CSV_HEADER = w.CSV_HEADER   # single source of truth (matches extract_stream.py)


def main():
    p = argparse.ArgumentParser(
        description='W5500 DLIA stream host receiver - live numeric readout of '
                    'Vpp_body, Vpp_ref, phase_body, phase_ref, delta_phase. '
                    'Edit USER CALIBRATION for gain.')
    p.add_argument('--host', default='0.0.0.0')
    p.add_argument('--port', type=int, default=5000)
    p.add_argument('--csv', metavar='FILE')
    p.add_argument('--max-samples', type=int, default=None)
    args = p.parse_args()

    # Per-channel calibration: shared DSP constants (in Calibration), empirical
    # factor per channel. Calibration multiplies magnitude by mag_scale, so
    # "divide by factor" = pass 1/factor.
    cal_b = w.Calibration(adc_vref_pp=ADC_VREF_PP, mag_scale=1.0 / MAG_DIVIDE_BODY)
    cal_r = w.Calibration(adc_vref_pp=ADC_VREF_PP, mag_scale=1.0 / MAG_DIVIDE_REF)
    ps, p2d       = w.PHASE_SCALE, w.PHASE_TO_DEG
    vpp_b, vrms_b = cal_b.mag_to_vpp, cal_b.mag_to_vrms   # for mag_body
    vpp_r, vrms_r = cal_r.mag_to_vpp, cal_r.mag_to_vrms   # for mag_ref

    csv_f = None
    csv_buf = []
    FLUSH_AT = 2000
    if args.csv:
        csv_f = open(args.csv, 'w', newline='', buffering=1 << 20)
        csv_f.write(CSV_HEADER)

    disp = w.LiveValues(
        ['Vpp_body (V)', 'Vpp_ref (V)', 'phase_body (deg)',
         'phase_ref (deg)', 'delta_phase (deg)', 'rate (kSPS)'],
        title='DLIA live values') if SHOW_LIVE else None

    def on_record(n, rec):
        mb, pb, mr, pr, dp = rec
        if csv_f is not None:
            csv_buf.append(
                f"{n},{mb},{mb*vpp_b:.11g},{mb*vrms_b:.11g},{pb*ps:.11g},{pb*p2d:.11g},"
                f"{mr},{mr*vpp_r:.11g},{mr*vrms_r:.11g},{pr*ps:.11g},{pr*p2d:.11g},"
                f"{dp*ps:.11g},{dp*p2d:.11g}\r\n")
            if len(csv_buf) >= FLUSH_AT:
                csv_f.write(''.join(csv_buf))
                csv_buf.clear()

    def on_window(s):
        if disp is None:
            return
        mb, pb, mr, pr, dp = s['last_rec'] or (0, 0, 0, 0, 0)
        disp.update([
            f"{mb*vpp_b:.4f} V",
            f"{mr*vpp_r:.4f} V",
            f"{pb*p2d:+.3f}",
            f"{pr*p2d:+.3f}",
            f"{dp*p2d:+.3f}",
            f"{s['avg_ksps']:.1f}",
        ])

    srv = w.StreamServer(host=args.host, port=args.port)
    try:
        srv.serve(on_record=on_record, on_window=on_window, max_samples=args.max_samples)
        if args.max_samples:
            print(f"[host] reached --max-samples ({srv.samples}), stopping", flush=True)
    except KeyboardInterrupt:
        print(f"[host] stopping at sample {srv.samples}", flush=True)
    except PermissionError as e:
        path = getattr(e, 'filename', args.csv) or '<unknown>'
        print(f"[host] cannot open '{path}': {e.strerror or 'permission denied'} "
              f"(is it open in Excel?)", file=sys.stderr)
        sys.exit(1)
    except OSError as e:
        print(f"[host] socket error: {e}", file=sys.stderr)
        sys.exit(1)
    finally:
        if csv_f is not None and csv_buf:
            csv_f.write(''.join(csv_buf))
        if csv_f:
            csv_f.close()
        if disp is not None:
            disp.finalize()


if __name__ == '__main__':
    main()
