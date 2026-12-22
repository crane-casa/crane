# Testing: Random Tests of a Scheduler Draw Phases, Not Only Events

**Date**: 2026-12-22
**Lesson**: Code that keeps a bound with counters (when the next pass comes, what counts as old) is tested by random PHASES, in which one kind of event happens alone for longer than any of its intervals; a steady mix of all events never reaches the state its proof forgot.

**Why**: A bound that is checked on the path of one event holds only while that event happens. A proof in a comment hides this in half a sentence ("or a pass had come at that mark"), and a random test that draws each event by itself makes every kind come every few steps.

**What Happened**: The heap's quarantine must always find enough old blocks to let go when a pass comes. What the nodes' blocks brought since the last pass was checked where a general block's free made a mark. A test of 240,000 random frees, large blocks and small ones among nodes, never failed. A page did (GitHub #813): a table's old storage of 256 KiB left the quarantine in its turn, what was held fell by that much, the next pass stayed where it was, and 40,000 createElement calls freed nodes and nothing else. The pass found nothing old, took one from a count of zero, and the release build ended there.

**Fix**:

1. Read the counters where it stopped. `lldb --batch` on the release build prints the fields of the frame below the panic; "90 KiB held when last settled, next pass at 515 KiB" named the cause before any test ran.
2. Model the counters alone, without the memory: 100 lines of Python run a million frees in a few seconds. The old rule failed in 1 run of 25 with phases drawn evenly, and in half of them with phases shaped like the page's; the new one in none of 2,900.
3. Give the test the same phases: a large block, nodes alone, a few small blocks, nodes alone for longer than the cap, then all by turns.
4. Make the bound follow the quantity it is about (where more leaves than came, the next pass comes sooner by as much), so that no event has to happen for it to hold.

**Takeaway**: **Draw how long one kind of event happens alone, not only which event is next; and ask of every bound which event checks it, and what happens while that event does not come.**
