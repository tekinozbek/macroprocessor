# A library program that imports another one, and keeps its own state.
import testlib
from testlib import double as twice

runs = 0
runs += 1  # top-level code runs once, however many times it is imported
count = 0
NAME = "counter"


def bump(by=1):
    global count
    count += by
    return count


def doubled():
    return twice(count) + testlib.double(0)
