# =============================================================================
# eit_system.sdc  —  Timing Constraints
# EIT Digital Demodulator — DE0-Nano-SoC + 2× AD9254BCPZ-150 + W5500 Ethernet
# Top-level: eit_system_top
#
# SUMBER PARAMETER (AD9254 Datasheet, Table 4):
#   CLK Period      : 6.667 ns  (150 MSPS)
#   t_S  Setup      : 1.9 ns min
#   t_H  Hold       : 3.0 ns min
#   t_PD Data Delay : 3.1–4.8 ns
#   t_DCO           : 4.4 ns typ
#   Jitter          : 0.1 ps rms
#
# SUMBER PARAMETER (W5500 Datasheet, AC Characteristics):
#   SPI SCK max     : 80 MHz
#   t_SU MOSI→SCKr  : 7 ns min  (slave setup)
#   t_H  SCKr→MOSI  : 7 ns min  (slave hold)
#   t_DC SCKf→MISO  : 7 ns max  (slave clock-to-output)
#   t_CS SCSn high  : 15 ns min
#   t_RST low pulse : 500 ns min
#
# METODOLOGI input_delay ADC (source-synchronous, center-aligned):
#   PCB trace skew estimate = ±0.3 ns
#   -max = CLK_period - t_S_min + PCB_skew = 6.667 - 1.9 + 0.3 = 5.1 ns
#   -min = t_H_min - PCB_skew              = 3.0 - 0.3          = 2.7 ns
#
# METODOLOGI W5500 SPI:
#   The SPI master toggles SCK from a clk_50mhz-clocked flop. Declaring
#   W5500_SCK as a generated clock at the *port* causes Quartus to
#   auto-promote the internal sck register to a (no-period) clock node,
#   which makes every flop in the SPI master look like a CDC sink and
#   produces phantom setup violations.
#
#   Instead: treat W5500_{SCK,MOSI,CS_n,MISO} as ordinary I/O bounded by
#   set_max_delay/set_min_delay relative to clk_50mhz. SCK max 25 MHz →
#   half-period 20 ns, slave t_SU=7 ns → ~12 ns max-delay budget on the
#   FPGA side, with massive board headroom.
# =============================================================================


# =============================================================================
# 1. Base Clock — 50 MHz board oscillator
# =============================================================================
create_clock \
    -name   {clk_50mhz} \
    -period  20.000 \
    [get_ports {clk_50mhz}]


# =============================================================================
# 2. PLL Output Clocks — gclk instance
# =============================================================================
derive_pll_clocks


# =============================================================================
# 3. ADC Output Clocks — ADA_DCO dan ADB_DCO (mesochronous, 150 MHz)
# =============================================================================
create_clock \
    -name   {ADA_DCO} \
    -period  6.667 \
    [get_ports {ADA_DCO}]

create_clock \
    -name   {ADB_DCO} \
    -period  6.667 \
    [get_ports {ADB_DCO}]


# =============================================================================
# 4. Clock Uncertainty
# =============================================================================
derive_clock_uncertainty

set_clock_uncertainty -add -from {ADA_DCO} -to {ADA_DCO} 0.100
set_clock_uncertainty -add -from {ADB_DCO} -to {ADB_DCO} 0.100


# =============================================================================
# 5. Clock Groups — async domain declaration
#
#    ADA_DCO and ADB_DCO come from physically independent ADC chips: async.
#    clk_50mhz drives the W5500 logic and the FPGA fabric, async to both.
#    No W5500_SCK clock here — SCK is just an output pin (see §8).
# =============================================================================
set_clock_groups -asynchronous \
    -group { ADA_DCO } \
    -group { ADB_DCO } \
    -group { clk_50mhz }


# =============================================================================
# 6. Input Delay — ADA_D dan ADB_D (source-synchronous from each ADC)
# =============================================================================
set_input_delay -clock {ADA_DCO} -max 5.1 [get_ports {ADA_D[*]}]
set_input_delay -clock {ADA_DCO} -min 2.7 [get_ports {ADA_D[*]}]

set_input_delay -clock {ADB_DCO} -max 5.1 [get_ports {ADB_D[*]}]
set_input_delay -clock {ADB_DCO} -min 2.7 [get_ports {ADB_D[*]}]


# =============================================================================
# 7. CDC — async_fifo_gray internal pointer crossings
#    (ADB_DCO→ADA_DCO for the ADC alignment FIFO, and ADA_DCO→clk_50mhz for
#    the W5500 streamer FIFO). Redundant with set_clock_groups above; kept
#    as documentation of intent.
# =============================================================================
set_false_path \
    -from [get_registers {*async_fifo_gray*wp_gray*}] \
    -to   [get_registers {*async_fifo_gray*wp_gray_r1*}]

set_false_path \
    -from [get_registers {*async_fifo_gray*rp_gray*}] \
    -to   [get_registers {*async_fifo_gray*rp_gray_r1*}]


# =============================================================================
# 8. W5500 SPI — bound pad delays directly (no generated-clock on SCK)
#
#    SCK is launched at clk_50mhz cadence; MOSI and CS_n likewise. With a
#    25 MHz SCK (half period 20 ns) and the W5500's 7 ns slave setup, the
#    FPGA only needs to keep intra-FPGA propagation under ~12 ns.
#
#    Likewise for MISO: it's sampled by a clk_50mhz flop (not by SCK), so
#    we constrain the pad-to-flop path bounded by 12 ns. Plenty.
# =============================================================================
set_max_delay 12.0 -from [get_clocks {clk_50mhz}] -to [get_ports {W5500_SCK}]
set_max_delay 12.0 -from [get_clocks {clk_50mhz}] -to [get_ports {W5500_MOSI}]
set_max_delay 12.0 -from [get_clocks {clk_50mhz}] -to [get_ports {W5500_CS_n}]

set_min_delay  0.0 -from [get_clocks {clk_50mhz}] -to [get_ports {W5500_SCK}]
set_min_delay  0.0 -from [get_clocks {clk_50mhz}] -to [get_ports {W5500_MOSI}]
set_min_delay  0.0 -from [get_clocks {clk_50mhz}] -to [get_ports {W5500_CS_n}]

set_max_delay 12.0 -from [get_ports {W5500_MISO}] -to [get_clocks {clk_50mhz}]
set_min_delay  0.0 -from [get_ports {W5500_MISO}] -to [get_clocks {clk_50mhz}]


# =============================================================================
# 9. False Path — Static / Forwarded-Clock Output Pins
#     (board-edge clocks, AD_sclk, and W5500 reset)
# =============================================================================
set_false_path -to [get_ports {AD_sclk}]
set_false_path -to [get_ports {ADA_CLK_P}]
set_false_path -to [get_ports {ADA_CLK_N}]
set_false_path -to [get_ports {ADB_CLK_P}]
set_false_path -to [get_ports {ADB_CLK_N}]

# W5500_RST_n is held low 1 ms at boot then static — quasi-DC
set_false_path -to [get_ports {W5500_RST_n}]


# =============================================================================
# 10. False Path — W5500 status / debug outputs (to LEDs, SignalTap, GPIO)
#     No synchronous receiver, so the pad-to-board timing is "don't care".
#     Internal paths *to* the launch flop are still analyzed against
#     clk_50mhz, so the FFs themselves remain timing-closed.
# =============================================================================
set_false_path -to [get_ports {w5500_init_done}]
set_false_path -to [get_ports {w5500_init_error}]
set_false_path -to [get_ports {w5500_versionr[*]}]
set_false_path -to [get_ports {w5500_sn_sr[*]}]
set_false_path -to [get_ports {w5500_init_step[*]}]
set_false_path -to [get_ports {w5500_fifo_overflow}]
set_false_path -to [get_ports {w5500_streamer_busy}]
set_false_path -to [get_ports {w5500_samples_sent[*]}]
set_false_path -to [get_ports {w5500_batches_sent[*]}]
set_false_path -to [get_ports {w5500_last_tx_fsr[*]}]
set_false_path -to [get_ports {w5500_last_tx_wr[*]}]
