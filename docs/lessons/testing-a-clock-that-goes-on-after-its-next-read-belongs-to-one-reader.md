# Testing: A clock that goes on after its next read belongs to one reader

**Date**: 2026-12-25
**Lesson**: Where a test sets its clock to go on "after the next read", no other thread of what it tests may read that clock: a new reader takes the read that the
test counted on, and the test waits for ever.

**Why**: `TestClock.jumpAfterNextRead` (tests/devtools/mcp_test_clock.zig) lets a call begin at one time and be late at its next look, without a sleep. It says that the
call's own read is the next one. That is true as long as the server reads its clock on the thread of the call and nowhere else. The clock is the server's, handed to
every part of it, so a part that is added later has it too.

**What Happened**: The MCP server got a thread that looks after each batch of events whether a client has something to hear, at most once a second for each, by
the server's clock (GitHub #1494). It read the clock at every look, also when there was no client to tell. One run of 1,056 tests on a busy Mac had a look between the
test's line and its call: the jump was taken, the call began behind it, and a `fill` that should have given up after five seconds of that clock never did: 300 s, and
then the launcher ended it. Alone the test passed every time.

**Fix**: The thread reads the clock when there is something that might be too early to tell, and not else, which also spares each look a read. A test holds it: the
clock is set to go on, a page says five thousand things that nobody has asked for, and the jump is still there.

**Takeaway**: **When something new reads a clock, a random source or a queue that tests drive by its next use, look for the tests that count the uses.** And a test
that hung once under load and passes alone is a race between two readers until it is explained.
