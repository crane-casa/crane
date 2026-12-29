# Testing: A cross-origin frame's resource entry ends at its load, unless its answer has Timing-Allow-Origin

**Date**: 2026-12-28
**Lesson**: A page's `responseEnd` for a frame of another origin is the time of the frame's `load`, not of its answer, so a test that counts from it passes whatever the browser does.

**Why**: HTML gives such a frame a fallback entry (the iframe load event steps, with the pending resource-timing start time): what the network did is another site's secret. `Timing-Allow-Origin` on the answer gives the real times.

**What Happened**: GitHub #2028 asked that a test of frames that commit side by side count from each frame's own `responseEnd` to its `load`, "with no header of the server's". Written so, all twelve frames waited 0 busy tasks, in a page that was busy for five of them. With the header on the child's answer they wait 2 to 5, and up to 25 where Crane commits them one after another.

**Fix**: The child is asked for with `?pipe=header(Timing-Allow-Origin,*)`, and the test looks at the entry's `requestStart`, which is 0 in a fallback entry. A runner with the repair of #218 taken out (one line) showed that the test can fail, and where its limit belongs.

**Takeaway**: **Print what a new measure gives before choosing its limit: a value that is the same for every case measures nothing. Then take the repair out and see it move.**
