# The boot loader, the first part of every program. The CPU starts here after a reset, in the
# flash. It copies the program to the RAM, sets it up for C, and calls main.
#
# The program is made for address 0, in the RAM. The part before in_ram runs in the flash, so
# it can't use la or call: those count from where the CPU is now.
# _edata, __bss_start and _end come from the linker: it knows how big the program is.

    .section .init                  # Put this first in the file
    .globl _start
_start:                             # Runs in the flash
    li   t0, 0x00900000             # From: the start of this file, in the flash
    li   t1, 0                      # To: the start of the RAM
    lui  t2, %hi(_edata)            # Until: the end of the code and data
    addi t2, t2, %lo(_edata)
copy:
    lw   t3, 0(t0)
    sw   t3, 0(t1)
    addi t0, t0, 4
    addi t1, t1, 4
    bltu t1, t2, copy
    lui  t0, %hi(in_ram)            # Jump to the copy in the RAM
    jalr zero, %lo(in_ram)(t0)

in_ram:                             # Runs in the RAM
    li   sp, 0x10000                # The stack starts at the end of the 64 KB and grows down
.option push
.option norelax                     # The linker may count addresses from gp, but not this one
    la   gp, __global_pointer$      # The middle of the variables, so they are quick to reach
.option pop
    la   t0, __bss_start            # Variables without a value must start at 0
    la   t1, _end
clear:
    bgeu t0, t1, run
    sb   zero, 0(t0)
    addi t0, t0, 1
    j    clear
run:
    call main
stop:
    j    stop                       # main returned
