#!/usr/bin/env python3
"""
w5500_stream.py - Shared core for the W5500 TCP-stream host receivers.

Single source of truth for the three things that must NOT drift between the
host tools (dlia_w5500_host.py live view and dlia_w5500_collect.py collector):

  1. The on-wire record format  -> must mirror the FPGA's `sample_word` concat
     in eit_w5500_streamer.v.
  2. The signal-chain calibration -> hardware constants must mirror the Verilog
     RTL (cordic_iq.v, lock_in_accum.v, my_nco.v, nco_mixer_pipe.v).
  3. The network receive path   -> a dedicated receiver thread that drains the
     TCP socket promptly, so recv() never back-pressures the W5500's 16 KiB TX
     buffer and overflows the FPGA's async FIFO (which would silently drop
     samples below 100 kSPS).

Both host scripts are thin CLIs over this module.

WIRE FORMAT (big-endian, 20 bytes/sample, ~100 kSPS)
    offset  type  field
       0    u32   mag_body       CORDIC magnitude, body channel
       4    i32   phase_body     Q1.31 phase, body, range [-pi, +pi)
       8    u32   mag_ref        CORDIC magnitude, reference channel
      12    i32   phase_ref      Q1.31 phase, reference
      16    i32   delta_phase    Q1.31 phase difference (body - ref), wrap-safe
"""

import math
import queue
import socket
import struct
import threading
import time

# ── Wire format (mirror eit_w5500_streamer.v sample_word concat order) ───────
RECORD_SIZE  = 20
RECORD_FMT   = '>IiIii'                 # u32, i32, u32, i32, i32 - big-endian
FIELDS       = ('mag_body', 'phase_body', 'mag_ref', 'phase_ref', 'delta_phase')
PHASE_SCALE  = math.pi / (1 << 31)      # Q1.31 -> radians
DEG_SCALE    = 180.0 / math.pi          # radians -> degrees
PHASE_TO_DEG = PHASE_SCALE * DEG_SCALE  # Q1.31 -> degrees (one multiply)

# ── CSV column names — single source of truth ───────────────────────────────
# Both the writers (dlia_w5500_host.py live host, dlia_w5500_collect.py) and the
# reader (extract_stream.py) import these, so the written and expected headers
# can NEVER drift. Row writers MUST emit values in CSV_COLUMNS order.
CSV_COL_SAMPLE         = "sample_n"
CSV_COL_MAG_BODY       = "mag_body"
CSV_COL_VPP_BODY       = "vpp_body_V"
CSV_COL_VRMS_BODY      = "vrms_body_V"
CSV_COL_PHASE_BODY_RAD = "phase_body_rad"
CSV_COL_PHASE_BODY_DEG = "phase_body_deg"
CSV_COL_MAG_REF        = "mag_ref"
CSV_COL_VPP_REF        = "vpp_ref_V"
CSV_COL_VRMS_REF       = "vrms_ref_V"
CSV_COL_PHASE_REF_RAD  = "phase_ref_rad"
CSV_COL_PHASE_REF_DEG  = "phase_ref_deg"
CSV_COL_DELTA_RAD      = "delta_phase_rad"
CSV_COL_DELTA_DEG      = "delta_phase_deg"

CSV_COLUMNS = [
    CSV_COL_SAMPLE,
    CSV_COL_MAG_BODY, CSV_COL_VPP_BODY, CSV_COL_VRMS_BODY,
    CSV_COL_PHASE_BODY_RAD, CSV_COL_PHASE_BODY_DEG,
    CSV_COL_MAG_REF, CSV_COL_VPP_REF, CSV_COL_VRMS_REF,
    CSV_COL_PHASE_REF_RAD, CSV_COL_PHASE_REF_DEG,
    CSV_COL_DELTA_RAD, CSV_COL_DELTA_DEG,
]
CSV_HEADER = ",".join(CSV_COLUMNS) + "\r\n"


def decode(payload):
    """Yield (mag_b, ph_b, mag_r, ph_r, dph) tuples from a bytes payload whose
    length is an exact multiple of RECORD_SIZE."""
    return struct.iter_unpack(RECORD_FMT, payload)


class Calibration:
    """CORDIC-magnitude -> input-voltage calibration.

    The HARDWARE constants below are locked to the FPGA RTL; change them only
    if you change the corresponding Verilog parameter. adc_vref_pp and mag_scale
    are the per-setup knobs a user is expected to tune.

        mag_raw = K_CORDIC * ACCUM_LEN * Vin_peak_LSB * NCO_AMP_PEAK
                  -------------------------------------------------
                                2 * 2^ACCUM_SHIFT
    """
    # Hardware-locked (Verilog)
    K_CORDIC     = 1.6468     # cordic_iq.v        STAGES = 16
    ACCUM_LEN    = 1500       # lock_in_accum.v    ACCUM_LEN = 1500
    ACCUM_SHIFT  = 11         # lock_in_accum.v    ACCUM_SHIFT = 11
    NCO_AMP_PEAK = 32767      # my_nco.v           OUT_W = 16
    ADC_BITS     = 14         # nco_mixer_pipe.v   DATA_A/B signed [13:0]

    def __init__(self, adc_vref_pp=4.0, mag_scale=1.0):
        self.adc_vref_pp = adc_vref_pp
        self.mag_scale   = mag_scale
        self.mag_per_lsb_peak = (self.K_CORDIC * self.ACCUM_LEN * self.NCO_AMP_PEAK
                                 / (2.0 * (1 << self.ACCUM_SHIFT)))
        self.adc_lsb_volts = adc_vref_pp / (1 << self.ADC_BITS)
        self.mag_to_vpp    = mag_scale * 2.0 * self.adc_lsb_volts / self.mag_per_lsb_peak
        self.mag_to_vrms   = self.mag_to_vpp * 0.35355339059327373  # 1/(2*sqrt(2))

    def vpp(self, mag):
        return mag * self.mag_to_vpp

    def vrms(self, mag):
        return mag * self.mag_to_vrms

    def vpeak(self, mag):
        """CORDIC magnitude -> ADC input voltage (peak, volts)."""
        return (mag / self.mag_per_lsb_peak) * self.adc_lsb_volts


class StreamServer:
    """Threaded TCP listener for the FPGA stream.

    Accepts one connection at a time. A dedicated receiver thread drains the
    socket into a queue; the calling thread decodes records and invokes
    on_record(n, rec) per sample and on_window(stats) about once per second.
    Loops back to listening when the peer closes, so the FPGA's keep-alive /
    reconnect retries are picked up automatically. Returns when max_samples is
    reached or stop() is called.
    """

    def __init__(self, host='0.0.0.0', port=5000,
                 recv_size=1 << 18, rcvbuf=4 << 20,
                 backlog_warn_at=32 << 20):
        self.host = host
        self.port = port
        self.recv_size = recv_size
        self.rcvbuf = rcvbuf
        self.backlog_warn_at = backlog_warn_at
        self._stop = threading.Event()
        self.samples = 0

    def stop(self):
        self._stop.set()

    @staticmethod
    def _receiver(conn, rx_queue, rx_stats, stop_evt, recv_size):
        try:
            while not stop_evt.is_set():
                chunk = conn.recv(recv_size)
                if not chunk:
                    break
                rx_stats['bytes'] += len(chunk)
                rx_queue.put(chunk)
        except OSError:
            pass
        finally:
            rx_queue.put(None)   # EOF sentinel

    def serve(self, on_record=None, on_window=None, max_samples=None,
              log=print):
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind((self.host, self.port))
        srv.listen(1)
        try:
            while not self._stop.is_set():
                log(f"[host] listening on {self.host}:{self.port} ...")
                srv.settimeout(0.5)
                try:
                    conn, addr = srv.accept()
                except socket.timeout:
                    continue
                conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                try:
                    conn.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, self.rcvbuf)
                except OSError:
                    pass
                log(f"[host] connection from {addr[0]}:{addr[1]}")
                reached_max = self._serve_conn(conn, on_record, on_window,
                                               max_samples, log)
                if reached_max or self._stop.is_set():
                    break
        finally:
            srv.close()
        return self.samples

    def _serve_conn(self, conn, on_record, on_window, max_samples, log):
        rx_queue = queue.Queue()
        rx_stats = {'bytes': 0}
        stop_evt = threading.Event()
        rx_thread = threading.Thread(
            target=self._receiver,
            args=(conn, rx_queue, rx_stats, stop_evt, self.recv_size),
            daemon=True)
        rx_thread.start()

        buf = bytearray()
        t_conn_start = time.time()
        t_last_stats = t_conn_start
        bytes_this_conn = 0
        samples_this_conn = 0
        samples_at_last_window = 0
        bytes_at_last_window = 0
        backlog_warned = False
        reached_max = False
        last_rec = None

        try:
            while not self._stop.is_set():
                try:
                    chunk = rx_queue.get(timeout=0.25)
                except queue.Empty:
                    if on_window:
                        on_window(self._stats(samples_this_conn, bytes_this_conn,
                                              0, 0, t_conn_start, rx_stats,
                                              bytes_this_conn, last_rec, idle=True))
                    continue
                if chunk is None:
                    if bytes_this_conn == 0:
                        log("[host] probe / empty connection - back to listening")
                    else:
                        log("[host] peer closed connection - back to listening")
                    break

                buf.extend(chunk)
                bytes_this_conn += len(chunk)

                n_recs = len(buf) // RECORD_SIZE
                if n_recs:
                    payload = bytes(buf[:n_recs * RECORD_SIZE])
                    del buf[:n_recs * RECORD_SIZE]
                    for rec in decode(payload):
                        last_rec = rec
                        if on_record:
                            on_record(self.samples, rec)
                        self.samples += 1
                        samples_this_conn += 1
                        if max_samples is not None and self.samples >= max_samples:
                            reached_max = True
                            break
                if reached_max:
                    break

                now = time.time()
                window = now - t_last_stats
                if window >= 1.0:
                    if on_window:
                        d_samples = samples_this_conn - samples_at_last_window
                        d_bytes = bytes_this_conn - bytes_at_last_window
                        on_window(self._stats(samples_this_conn, bytes_this_conn,
                                              d_samples, d_bytes, t_conn_start,
                                              rx_stats, bytes_this_conn, last_rec,
                                              window=window))
                    t_last_stats = now
                    samples_at_last_window = samples_this_conn
                    bytes_at_last_window = bytes_this_conn
                    backlog = rx_stats['bytes'] - bytes_this_conn
                    if backlog > self.backlog_warn_at and not backlog_warned:
                        backlog_warned = True
                        log("[host] WARNING: consumer cannot keep up with the "
                            "stream; backlog is growing (drop --csv or --plot).")
        finally:
            stop_evt.set()
            try:
                conn.close()
            except OSError:
                pass
            rx_thread.join(timeout=2.0)
        return reached_max

    @staticmethod
    def _stats(samples_conn, bytes_conn, d_samples, d_bytes, t_start,
               rx_stats, decoded_bytes, last_rec, window=1.0, idle=False):
        elapsed = max(time.time() - t_start, 1e-9)
        return {
            'samples_conn': samples_conn,
            'bytes_conn': bytes_conn,
            'win_ksps': d_samples / 1000.0 / window if window else 0.0,
            'win_kib_s': d_bytes / 1024.0 / window if window else 0.0,
            'avg_ksps': samples_conn / 1000.0 / elapsed,
            'backlog_kib': (rx_stats['bytes'] - decoded_bytes) / 1024.0,
            'last_rec': last_rec,
            'idle': idle,
        }


class LivePlot:
    """Decimated 3-pane live plot shared by both hosts.

    The caller supplies the three y-axis labels and, per sample, three already-
    scaled y-values via push(). Only every `decimation`-th sample is kept, so
    the per-sample cost on the hot path is one counter compare.
    """

    def __init__(self, ylabels, n=2000, decimation=100, figsize=(9, 6)):
        import matplotlib
        matplotlib.use('TkAgg')
        import matplotlib.pyplot as plt
        from collections import deque

        plt.ion()
        self.plt = plt
        self.fig, self.axes = plt.subplots(3, 1, sharex=True, figsize=figsize)
        for ax, lbl in zip(self.axes, ylabels):
            ax.set_ylabel(lbl)
            ax.grid(True, alpha=0.3)
        self.axes[2].set_xlabel('sample index')

        self.xs = deque([0] * n, maxlen=n)
        self.bufs = [deque([0] * n, maxlen=n) for _ in range(3)]
        self.lines = []
        for ax, b in zip(self.axes, self.bufs):
            (ln,) = ax.plot(list(self.xs), list(b), lw=0.8)
            self.lines.append(ln)
        self.fig.tight_layout()
        self.decimation = decimation
        self._since = 0

    def push(self, sample_n, y0, y1, y2):
        self._since += 1
        if self._since < self.decimation:
            return
        self._since = 0
        self.xs.append(sample_n)
        self.bufs[0].append(y0)
        self.bufs[1].append(y1)
        self.bufs[2].append(y2)

    def refresh(self):
        xs = list(self.xs)
        for i, ln in enumerate(self.lines):
            ln.set_xdata(xs)
            ln.set_ydata(list(self.bufs[i]))
            self.axes[i].relim()
            self.axes[i].autoscale_view()
        self.fig.canvas.draw_idle()
        self.fig.canvas.flush_events()

    def finalize(self):
        self.plt.ioff()
        print("[host] plot window left open - close it to exit.", flush=True)
        self.plt.show()


class LiveValues:
    """Small window showing labeled numbers updated in place - no graph, no
    terminal scrolling. Values are stacked vertically so long readings never run
    off the edge. Call update() from the serve loop's window callback."""

    def __init__(self, labels, title='live values', figsize=(4.8, 3.4)):
        import matplotlib
        matplotlib.use('TkAgg')
        import matplotlib.pyplot as plt

        plt.ion()
        self.plt = plt
        self.fig, ax = plt.subplots(figsize=figsize)
        ax.axis('off')
        try:
            self.fig.canvas.manager.set_window_title(title)
        except Exception:
            pass
        self.texts = []
        n = max(len(labels), 1)
        for i, lab in enumerate(labels):
            y = 1.0 - (i + 0.5) / n
            ax.text(0.05, y, lab, transform=ax.transAxes, fontsize=12,
                    va='center', ha='left')
            t = ax.text(0.95, y, '--', transform=ax.transAxes, fontsize=16,
                        va='center', ha='right', family='monospace')
            self.texts.append(t)
        self.fig.tight_layout()
        self.fig.canvas.draw_idle()
        self.fig.canvas.flush_events()

    def update(self, values):
        for t, v in zip(self.texts, values):
            t.set_text(v)
        self.fig.canvas.draw_idle()
        self.fig.canvas.flush_events()

    def finalize(self):
        self.plt.ioff()
        print("[host] value window left open - close it to exit.", flush=True)
        self.plt.show()
