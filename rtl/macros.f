# Hard macros used by the design, one name per line. Each one must be a
# directory in ip/sram22_sky130_macros/.
#   make sim   compiles the macro's Verilog model (<name>.v)
#   make syn   reads its timing file (<name>_<CORNER>.lib) and keeps the
#              macro as a black-box cell instead of synthesizing it
sram22_256x32m4w8
sram22_64x32m4w8
