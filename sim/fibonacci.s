# Shared ROM instructions through the result store (byte addresses).
# Data memory starts with words 0, 1, 10, 1 at addresses 0, 4, 8, 12.
# The result is F(10) = 55 at byte address 16.
    lw  x1, 0(x0)
    lw  x2, 4(x0)
    lw  x3, 8(x0)
    lw  x4, 12(x0)
loop:
    beq x3, x0, done
    add x5, x1, x2
    or  x1, x2, x0
    or  x2, x5, x0
    sub x3, x3, x4
    beq x0, x0, loop
done:
    sw  x1, 16(x0)

# The pipeline ROM additionally executes addi x31, x0, 5 here.
halt:
    beq x0, x0, halt
