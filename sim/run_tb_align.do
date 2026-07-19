# run_tb_align.do - minimal sim for tb_adc_align_counter
# Run from the project root in ModelSim:  do sim/run_tb_align.do
# Needs only 3 pure-RTL files; no gclk PLL or Altera libraries.

transcript on
if {[file exists work]} { vdel -lib work -all }
vlib work
vmap work work

vlog -vlog01compat -work work rtl/async_fifo_gray.v
vlog -vlog01compat -work work rtl/adc_capture_align.v
vlog -vlog01compat -work work sim/tb_adc_align_counter.v

vsim -t 1ps -voptargs="+acc" work.tb_adc_align_counter
add wave *
run -all
