# Testing: An allowance in a count needs a name for each of its units

**Date**: 2026-12-26
**Lesson**: A test that allows "at most two" has to say what the two are; a number without names is the number that the first machine happened to show.

**Why**: The allowance hides what it allows. Here it was "a turn that was under way as the look began", and it was two timers, which came every time. The turn that the words meant was the third, and it came only when the thread lost its processor.

**What Happened**: A test held the network thread to two turns in 300 ms while every transfer was paused (GitHub #1781). It failed once in fifteen runs on a loaded machine, with three. A trace of every wait (what the thread asked to wait for, what curl's timer said, how many sockets were ready, whether an agent had called) named them in one run: curl's timer for the server's next address, our own limit for a request that waits for an HTTP/2 session, and the turn that applies the pause. The third was read off the trace before it had been seen, and the first attempt to force it gave two turns: it needed the thread held back by some milliseconds as the pause woke it.

The proof that the new test still fails for a spinning thread passed twice for the wrong reason. The first change asked curl for a socket that it does not tell while a transfer runs; the second changed a branch that HTTP never takes. Both were compiled, and both polled nothing.

**Fix**:
- Record for each unit what caused it, and look at a run that passes, not only at one that fails.
- Ask for what the machine's load cannot change: the turns stop (one whole look without any), where a spinning thread turns in every look.
- When a change that must turn a test red leaves it green, show first that the changed line ran.

**Takeaway**: **Name every unit that a bound allows. If you cannot, the bound is a guess, and load will find the one that you did not count.**
