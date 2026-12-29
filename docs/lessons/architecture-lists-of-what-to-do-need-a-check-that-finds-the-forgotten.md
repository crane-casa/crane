# Architecture: Lists of what there is to do need a check that finds the forgotten

**Date**: 2026-12-28
**Lesson**: A loop that asks everything in every turn is slow and forgives whoever forgets to say that something has happened. Take the round away, and each place that forgot is an object that waits for ever.

**Why**: "Go through all of them and see what is ready" needs nobody's word. "Look at those that something has happened to" needs everybody's: each assignment that changes the answer, each callback, each end of a time, each way in which an owner goes.

**What Happened**: The agent and the network thread each went through all their requests in every turn, so that a page's thousandth request cost five times what its two hundredth did (GitHub #2073). With lists of what there is to do in their place, reading the code found some forty places that had to say so. Eight more came to light only by a check that still goes through all of them, by a test that does everything in a random order, and by the leak reports of the suites. Among them: a network thread that stopped reading a body itself, a client that had gone with its last answer, a connection whose handshake a transfer had already left, a request that went out again after its connection had ended, and a fetch that waited for two things, of which the first one ended.

**Fix**:

1. Give each thing its own links in the lists (an intrusive list): being put on one never fails for want of memory, and a thing that goes takes itself off.
2. In Debug builds keep the old round as a check, at the end of a turn: whatever it would have found that is in no list fails there, with its name and what is true of it. Ask for `builtin.mode == .debug`, not for `std.debug.runtime_safety`: what ships has that too, and there the check costs what the lists save, and ends the browser of somebody whose page would have missed one image.
3. Write a test that does everything in a random order, from the run's seed, and ends with "none is left". Let it run for an hour. What it leaves out is what it will not find: this one had no service worker at first, and both faults that the web tests found were there.
4. Prove both: take out one "something has happened" after the other, and see each one found, with the check and without it.

**Takeaway**: **Replace a round by lists, and keep the round as the check. What it finds in a test is what would have hung a page.**
