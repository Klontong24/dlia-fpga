# Digital Lock-in Amplifier

A two-channel **digital lock-in amplifier (DLIA)** on an Intel Cyclone V FPGA.

It measures the **magnitude** and **phase difference** between two input signals
(a *body* channel and a *reference* channel) in real time and streams the
results to a host PC over Ethernet (W5500 / TCP). The full signal chain — NCO,
IQ mixer, lock-in accumulator, and CORDIC — is hand-written Verilog RTL,
verified with cocotb golden-model tests and Verilog testbenches.

## Architecture

```
ADC_A ─[ADA_DCO]──────────────────────────────────► DATA_A
ADC_B ─[ADB_DCO]─► async FIFO (CDC) ─[ADA_DCO]────► DATA_B
DATA_A/B ─► nco_mixer_pipe ─► lock_in_accum ─► cordic ×2
                                                   │
                                        mag / phase (body & ref)
                                                   │
                                        delta_phase = φ_body − φ_ref
                                                   │
                                    eit_w5500_streamer ─► W5500 (TCP)
```

## Specifications

| Item | Value |
|------|-------|
| Target device | Intel Cyclone V SoC `5CSEMA4U23C6` |
| Top-level entity | `eit_system_top` (Quartus project: `DAQ1`) |
| Clocking | 50 MHz input → PLL (`gclk`) → 150 MHz DSP clock |
| SPI / W5500 domain | 50 MHz |
| Sample rate | 100 kSPS |
| Stream payload | 20 bytes/sample (`mag_body, phase_body, mag_ref, phase_ref, delta_phase`), TCP socket 0 |
| CORDIC phase format | Q1.31 signed, range [−π, +π) |

> **Naming.** The repository is `dlia-fpga`, but the Quartus project (`DAQ1`)
> and the top-level entity (`eit_system_top`) are kept as-is so the build,
> testbench, and simulation references stay intact.

## Repository layout

```
dlia-fpga/
├── DAQ1.qpf / DAQ1.qsf     # Quartus project & settings
├── rtl/                    # Synthesizable Verilog
│   ├── eit_system_top.v    #   top level
│   ├── ...                 #   DSP, CDC, ADC, and W5500 modules
│   └── ip/gclk/            #   Intel PLL IP (50 MHz → system clock)
├── sim/                    # Verilog testbenches + ModelSim .do scripts
├── cocotb/                 # cocotb (Python) unit tests + golden models
├── constraints/            # timing_adc.sdc
├── host/                   # PC-side Python tools (receiver + analysis)
└── docs/                   # Documentation (add your manual & figures here)
```

## RTL modules (`rtl/`)

| File | Purpose |
|------|---------|
| `eit_system_top.v` | Top level; wires the full two-channel pipeline and outputs `delta_phase`. |
| `my_nco.v` | Pipelined quarter-wave NCO (sin/cos) with a 32-bit phase accumulator. |
| `nco_mixer_pipe.v` | NCO and IQ mixer with a pipeline register stage. |
| `lock_in_accum.v` | Lock-in accumulator: integer-period integration with normalization. |
| `cordic_iq.v` | Pipelined CORDIC (vectoring mode): magnitude and phase from an IQ pair. |
| `async_fifo_gray.v` | Gray-pointer asynchronous FIFO for clock-domain crossing. |
| `adc_capture_align.v` | Dual-ADC capture and sample-time alignment. |
| `reset_sync.v` | Reset synchronizer (async assert, sync deassert). |
| `spi_master.v` | Generic SPI master, Mode 0. |
| `w5500_init.v` | Pure-RTL W5500 power-on init FSM (reset, VERSIONR check, MAC/IP, socket open+connect). |
| `eit_w5500_streamer.v` | Streams CORDIC results to the W5500 over TCP. |
| `w5500_data_link.v` | Wrapper tying the init FSM and the streamer together. |
| `w5500_bringup.v` | W5500 bring-up routine for initial SPI/link testing. |
| `top_adc_wrapper_standalone.v` | Standalone ADC-capture top level (alternate build target). |

## Verification

**cocotb + golden model** (`cocotb/`) — Python drives the RTL and checks it
against a NumPy reference. Requires `cocotb` and **Icarus Verilog**.

```bash
cd cocotb/my_nco && python runner.py     # or: cd cocotb/cordic_iq && make
```

Covered: `my_nco`, `nco_mixer_pipe`, `lock_in_accum`, `cordic_iq`, `async_fifo_gray`.

**Verilog testbenches** (`sim/`) — for the acquisition, CDC, and W5500 protocol
paths. Run from the repository root in ModelSim/Questa:

```tcl
vsim -do sim/run_tb_init.do        # W5500 init FSM
vsim -do sim/run_tb_data_link.do   # init + data link
vsim -do sim/run_tb_streamer.do    # result streamer
vsim -do sim/run_tb_align.do       # ADC capture/align
```

## Host tools (`host/`)

| File | Purpose |
|------|---------|
| `w5500_stream.py` | Shared core: parses the 20-byte frames from the TCP socket. |
| `dlia_w5500_host.py` | Live numeric readout (per-channel Vpp and phase, delta phase). |
| `dlia_w5500_collect.py` | One-shot collector: capture N samples → CSV. |
| `extract_stream.py` | Post-processes the CSV written by the host tool. |
| `extract.py` | Computes SNR for two raw ADC channels from a SignalTap capture. |
| `arb_noise_sinus.py` | Generates a test waveform (sine + noise). |
| `ex_boxcar_resp.py` | Boxcar / moving-average frequency-response analysis. |

```bash
pip install numpy pandas matplotlib
python host/dlia_w5500_host.py --help
```

## Build (Quartus)

1. Open `DAQ1.qpf` in **Quartus Prime** (Cyclone V support, e.g. 20.1+).
2. *Processing → Start Compilation* to produce `output_files/DAQ1.sof`.
3. Program the `.sof` with the **Programmer**.

Build outputs (`db/`, `output_files/`, …) are ignored by `.gitignore`; only
source is tracked.

## Documentation

See [`docs/`](docs/) for the manual and figures.

## License

Released under the [MIT License](LICENSE).
