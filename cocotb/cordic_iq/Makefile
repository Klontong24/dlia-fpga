# cocotb Makefile for cordic_iq
# Run:   make            (default sim: icarus)
#        make SIM=questa
#        make clean

SIM           ?= icarus
TOPLEVEL_LANG ?= verilog

VERILOG_SOURCES = $(realpath ../../rtl/cordic_iq.v)

TOPLEVEL = cordic_iq
MODULE   = test_cordic_iq

# Generate waves for GTKWave / Questa
COCOTB_HDL_TIMEUNIT      = 1ns
COCOTB_HDL_TIMEPRECISION = 1ps
WAVES = 1

include $(shell cocotb-config --makefiles)/Makefile.sim
