# Makefile for the BIST / DFT project
# Usage:
#   make py      - run the Python golden model (no install needed)
#   make iverilog- run with iverilog (if installed)
#   make clean   - remove generated files

.PHONY: py iverilog clean all

all: py

py:
	python sim/sim_bist.py

iverilog:
	iverilog -g2012 -o sim/bist.out rtl/alu_4bit.v rtl/lfsr.v rtl/misr.v rtl/bist_top.v sim/tb_bist.v
	vvp sim/bist.out

clean:
	rm -f sim/bist.out sim/bist.vcd
