# Architecture: A Part That Became Faster Changes the Order That Pages Count On

**Date**: 2026-12-26
**Lesson**: Pages rely on orders that no specification promises, because every browser has had them: two animation frames are over sooner than some dozens of scripts. When one side of such an order becomes ten times faster, the order turns round, and the page breaks with nothing wrong in either part. Repair it in the page's own units, how many of the one fall between two of the other, and not in milliseconds.

**Why**: The browsers take a script from their cache through another process, 1.6 to 3 ms with the work in it. Crane has the cache in its own and takes 0.5 ms. Animation frames follow a clock of 60 Hz in all of them. So Crane ran 30 scripts between two frames where the others run 6 to 10.

**What Happened**: The results page of a search engine hides its results two frames behind one script, and shows them once the last of 64 more has run. Version 0.1.0 showed them, 12 of 12 loads. A few batches later, with a faster cache and faster scripts, they stayed hidden in 10 of 12 loads on a Mac (GitHub #1759). No test failed: each part did what it should. The first idea for a repair was in milliseconds, a frame at once after a pause and the next one 4 ms later. It had two faults that only the measurement showed. The page had had a frame 8 ms before, so there was no pause. And a click of Playwright, which takes two equal frames for rest, would have come while an old animation still moved by its timer.

**Fix**: A frame that a page waits for comes with the display's refresh, or once 8 scripts from files of their own have run since it was asked for, whichever is first (src/browser/rendering.zig `scripts_to_a_frame`, with the table of the four beside it). It holds on a machine of any speed, and nothing else moves.

**Takeaway**: **When something becomes much faster, ask which order against another clock it may have turned round, and look for the pages that count on it. Give the order back as a count, never as a time.**
