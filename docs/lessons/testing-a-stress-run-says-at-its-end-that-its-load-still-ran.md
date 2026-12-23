# Testing: A stress run says at its end that its load still ran

**Date**: 2026-12-23
**Lesson**: A test that fails only beside a load is proven green only by a run that shows the load alive at its end.

**Why**: The load is a program too, and it can end early for a reason of its own. The run then goes on without it, and
everything passes, as it does on a quiet machine.

**What Happened**: A test of the WPT runner's server lost its port to another process (GitHub #937). To show it, two
processes opened and closed ports all the time while the test was launched a thousand times. Two such runs were
green, and the second of them was without the fix. The load had ended a few seconds after its start: each round it kept
two more sockets and let go of one, so it ran out of file descriptors, and its last words stood in the middle of a long
log. With the load corrected, 144 of 1,000 launches failed without the fix and none with it.

**Fix**:

1. Run the red first, beside the load. A stress run that cannot fail without the fix says nothing with it.
2. Count what the load still does at the end, before it is stopped, and print it beside the result:
   `echo "load still running: $(jobs -r | wc -l)"`.
3. A load that holds things lets go of as many as it takes: `while len(kept) > limit`, not `if`.

**Takeaway**: **A green run beside a load that died is a green run on a quiet machine: let the run print, at its end,
that the load was still there.**
