import numpy as np
import matplotlib.pyplot as plt
import os

# Base parameters
FTSZ = 1024
NAVG = 5

# Boxcar (moving-average) filter impulse responses and their cascades
h1 = np.ones(NAVG)
h2 = np.convolve(h1, h1)
h3 = np.convolve(h2, h1)
h4 = np.convolve(h3, h1)
h5 = np.convolve(h4, h1)
h6 = np.convolve(h5, h1)

# Normalized frequency for the theoretical plot
fq = np.arange(FTSZ) / (FTSZ - 1)

def get_normalized_db_fft(signal, size):
    """Return the FFT magnitude in normalized dB."""
    H = np.fft.fft(signal, n=size)
    magnitude = np.abs(H)
    # Avoid divide-by-zero in the log
    with np.errstate(divide='ignore'):
        db = 20 * np.log10(magnitude / np.max(magnitude))
    return db

# Theoretical frequency response of each cascade
H1_db = get_normalized_db_fft(h1, FTSZ)
H2_db = get_normalized_db_fft(h2, FTSZ)
H3_db = get_normalized_db_fft(h3, FTSZ)
H4_db = get_normalized_db_fft(h4, FTSZ)
H5_db = get_normalized_db_fft(h5, FTSZ)
H6_db = get_normalized_db_fft(h6, FTSZ)

# --- FIGURE 1: Boxcar cascade frequency response (theoretical) ---
plt.figure(1, figsize=(8, 5))
plt.plot(fq, H1_db, label=f'NAVG={NAVG} (x1)')
plt.plot(fq, H2_db, label='x2')
plt.plot(fq, H3_db, label='x3')
plt.plot(fq, H4_db, label='x4')
plt.plot(fq, H5_db, label='x5')
plt.plot(fq, H6_db, label='x6')

plt.ylabel('Filter response (dB)')
plt.xlabel('Normalized frequency (cycles/sample)')
plt.xlim(0, 0.5)
plt.ylim(-80, 3)
plt.title('Moving-average filter cascade frequency response')
plt.legend()
plt.grid(True)

# --- FIGURE 2 & 3: Simulation measurement comparison (if file exists) ---
if os.path.exists('filter_tb.dbl'):
    # Read double-precision binary data (2 rows: real and imaginary)
    cpx_raw = np.fromfile('filter_tb.dbl', dtype=np.float64)
    cpx_data = cpx_raw.reshape(2, -1)
    cpx = cpx_data[0, :] + 1j * cpx_data[1, :]
    
    DN = len(cpx)
    dfq = np.arange(DN) / (DN - 1)
    
    # Theoretical single-filter prediction at 2*DN spectral resolution
    dh = np.ones(32)
    dH = np.fft.fft(dh, n=2*DN)
    dH_normalized = dH / np.max(np.abs(dH))
    dH_db = 20 * np.log10(np.abs(dH_normalized[:DN]))  # Take half the spectrum (Nyquist)
    
    # Measured magnitude from simulation
    cpx_db = 20 * np.log10(np.abs(cpx) / np.max(np.abs(cpx)))
    
    plt.figure(2, figsize=(8, 5))
    plt.plot(dfq / 2, cpx_db, label='Measured')
    # Plot every 7th sample to match the '+' marker
    plt.plot(dfq[::7] / 2, dH_db[::7], '+', label='Predicted')
    plt.xlabel('Normalized Frequency (cycles/sample)')
    plt.ylabel('Filter response (dB)')
    plt.title('Filter response: measured vs predicted')
    plt.legend()
    plt.grid(True)
    
    plt.figure(3, figsize=(8, 4))
    plt.plot(dfq / 2, np.real(cpx), label='Real')
    plt.plot(dfq / 2, np.imag(cpx), label='Imag')
    plt.xlabel('Normalized Frequency (cycles/sample)')
    plt.ylabel('Amplitude')
    plt.title('Measured signal components (real & imaginary)')
    plt.legend()
    plt.grid(True)
else:
    print("\n[Info] File 'filter_tb.dbl' not found in the current directory.")
    print("[Info] Skipping Figures 2 and 3; showing the theoretical Figure 1 only.")

plt.show()