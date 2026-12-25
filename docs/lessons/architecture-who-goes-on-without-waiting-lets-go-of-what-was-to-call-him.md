# Architecture: Who Goes On Without Waiting Lets Go of What Was to Call Him

**Date**: 2026-12-25
**Lesson**: A step that waits for an event, and goes on without it on some ways, must take back its callback on each of those ways, the failures first.

**Why**: The object that the event would call is alive and valid until the step's own task has run. Nothing asserts, nothing is poisoned: the event finds it, queues its task a second time, and the first of the two frees it.

**What Happened**: The fetch of a script element has the parse of its response that began before the element came, and is told when that parse ends (GitHub #1369). Three ways on were written, all for a response with a body: the parse has ended and is taken, the parser waits for the script and the parse is let go of, or the fetch waits. A response that the page's policy refuses has no body. It went past the three and queued its task with the parse's end still to come. Where that came before the task had its turn, the task was queued twice, and the second one ran in freed memory. Every test was green, one of a refused script among them: it held the parse back until long after the task had run.

**Fix**: Where no body comes the parse is let go of. The callback asserts the one state in which somebody waits for it: a body, and no task queued. The test ends the parse between the two (tests/html/bst598_script_parse_test.zig, "the parse of a script that the page's policy refuses when its element comes is let go of at once").

**Takeaway**: **For each callback that a step arms, list the ways out of the step that do not wait for it, the failures first, and take it back on each; and have the callback assert the state that waits. A test of such a way must let the event come right after it, not long after.**
