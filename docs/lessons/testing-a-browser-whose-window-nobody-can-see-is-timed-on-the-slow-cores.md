# Testing: A browser whose window nobody can see is timed on the slow cores

**Date**: 2026-12-26
**Lesson**: Before you compare browsers on a Mac, print the clock of every row (its cycles over its CPU time) for every browser. One that runs in a window which nobody can see is put on the slow cores about two seconds after its page has loaded, and nothing in its times says so.

**Why**: macOS holds back what nobody looks at. A page of Safari's in a hidden window, or on a Mac whose screen is locked, reports `document.visibilityState` as `hidden`; its process falls from priority 47 to 4 and runs on the slow cores, at 1.0 to 2.6 GHz in place of 4.2, with more cycles for the same instructions. Its timers nearly stop as well: one of 10 ms fired six times in twelve seconds. Chrome and Firefox run headless in such a round and are not held back. Safari has no headless mode.

**What Happened**: The weekly round on a Mac showed Safari's times on the public performance page since December 13, 2026. On that day 32 of its 98 tests with a known clock ran under 3 GHz, and on December 26 it was 128 of 335. Crane had 2 of 386, Chrome and Firefox none. `style.focus-loop` "took" Safari 9.7 s where it had taken 2.0, with the same number of instructions (GitHub #1799). Four pages were cut off by a limit of time, which looked like a fault of Safari's. A comparison with the week before did not show it, because that week had the same fault.

**Fix**:
1. Read the clock of each row, not of the round: a third of the rows was wrong, and the median was 3.9 GHz. `perf_bench run` names the slow rows of each browser at its end, and the page's week leaves them out (`journal.isSlow`).
2. Ask the page itself whether it is seen: `document.visibilityState`, and a timer that counts.
3. Settings of WebKit's given to one launch of Safari as arguments did nothing, seven names of them, alone and together. A web view of the system does: in a window behind all others, with `_setWindowOcclusionDetectionEnabled:` off, `inactiveSchedulingPolicy` none, and the two switches for hidden pages off, its page counts as seen and stays on the fast cores.
4. A stand-in needs a control. Each test alone on its page ends before macOS holds Safari back, so Safari itself can be timed that way: over 24 tests the web view took 1.01 of its time, 0.99 of its instructions and 0.96 of its cycles. Rows from the middle of a page are no control: what ran before them ran on the slow cores.

**Takeaway**: **A figure without its clock can be the scheduler's. Print the clock of every row beside the figure, and check a stand-in against the real thing where the real thing is not held back.**
