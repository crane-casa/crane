# Testing: Waits of different length are over at one look on a busy host

**Date**: 2026-12-24
**Lesson**: A test that has a wait of 1 ms and one of 15 ms, and expects the first before the second, asks how busy the host is. When the loop looks again after 20 ms, both are over, and what runs first is the queues' order, not the waits'. Await the first before the second begins, and ask for the order at one look by itself, on a clock that only the page's script moves.

**Why**: An event loop reads the clock once for a look at its timers. All that is due then is taken in the order of its deadlines, but each becomes a task, and the tasks go by priority, by task source and by how many steps each took to get into its queue. Ten milliseconds between two deadlines are nothing to a thread that was not scheduled for twenty.

**What Happened**: Lane evt657's test of `scheduler.postTask(f, { delay })` (GitHub #58) began tasks with delays of 0, 1 and 15 ms and two timers in one script, and expected "now, soon, ..., late". It passed for hours, alone and in the lane's runs, and failed on the joined tree on a loaded host: "now, a timer before it, late, a timer after it, soon", with everything due at one look. On a virtual clock, with a first task that takes 20 ms of it, it did so each time.

Asked that way, the order also showed something that no wall clock had: the end of a delay queued a task that queued the task, so that a delayed task stood behind a timer that was due 9 ms after it (GitHub #1190).

**Fix**:
1. In a wall-clock test, await each wait whose end the next step relies on, before that step begins. Leave together only what is due in the order it was asked for: waits of the same length.
2. Ask for the order at one look on the test's own clock: `Browser.init(.., .{ .platform = .{ .virtual_clock = true } })`, a builtin that calls `platform.adapter.advanceClock`, all the waits begun by one script, and the clock moved past all of them before it returns (tests/html/evt657_s5_delay_is_over_test.zig).
3. To see whether a failing order is this, run the repaired file in many copies at once on a loaded host, and the old one on the virtual clock.

**Takeaway**: **Two deadlines order nothing unless the loop looks between them. A test says which look it means: it awaits the first wait, or it has all of them over at once.**
