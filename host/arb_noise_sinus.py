import numpy as np
import pandas as pd
import matplotlib.pyplot as plt

# --- Parameter ---
N = 16384
NOISE_LEVEL = 0.05

# --- Generate waveform ---
t = np.linspace(0, 1, N, endpoint=False)
sine = np.sin(2 * np.pi * t)
noise = NOISE_LEVEL * np.random.normal(0, 1, N)
waveform = np.clip(sine + noise, -1.0, 1.0)

# --- Preview plot ---
plt.plot(t[:500], waveform[:500])
plt.title('Preview: Sine + Noise')
plt.grid(True)
plt.show()

# --- Save next to this script ---
pd.DataFrame(waveform).to_csv('arb_sine_noise.csv', index=False, header=False, float_format='%.5f')
print("Saved: arb_sine_noise.csv")