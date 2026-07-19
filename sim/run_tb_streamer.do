transcript on
if {[file exists _tb_work]} {
    vdel -lib _tb_work -all
}
vlib _tb_work
vmap work _tb_work

vlog -vlog01compat -work work +incdir+rtl rtl/spi_master.v
vlog -vlog01compat -work work +incdir+rtl rtl/async_fifo_gray.v
vlog -vlog01compat -work work +incdir+rtl rtl/eit_w5500_streamer.v
vlog -vlog01compat -work work +incdir+rtl sim/tb_eit_w5500_streamer.v

vsim -t 1ps -lib work tb_eit_w5500_streamer
run -all
quit -f
