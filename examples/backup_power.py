# Backup power switchover (outputs E = 1 when A<10, outputs E = 0 when A>90)
if input.A < 10:
    output.E = 1
on_lt(input.A, 10, lambda: output.set("E", 1))
on_gt(input.A, 90, lambda: output.set("E", 0))
