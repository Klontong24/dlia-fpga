transcript on
if {[file exists _tb_work]} {
    vdel -lib _tb_work -all
}
vlib _tb_work
vmap work _tb_work

vlog -vlog01compat -work work +incdir+rtl rtl/spi_master.v
vlog -vlog01compat -work work +incdir+rtl rtl/async_fifo_gray.v
vlog -vlog01compat -work work +incdir+rtl rtl/eit_w5500_streamer.v
vlog -vlog01compat -work work +incdir+rtl rtl/w5500_init.v
vlog -vlog01compat -work work +incdir+rtl rtl/w5500_data_link.v
vlog -vlog01compat -work work +incdir+rtl sim/tb_w5500_data_link.v

vsim -t 1ps -lib work tb_w5500_data_link
run -all
quit -f
