# Architecture: A list that is exchanged takes its room with it

**Date**: 2026-12-25
**Lesson**: Where a step makes room in a list so that a later step cannot fail, whoever exchanges that list for another in between makes the room again, before it changes anything.

**Why**: `HistoryEntries.add` makes room among a navigable's listed entries for the pending one that it adds, and the entry is listed later with `insertAssumeCapacity`, in a place that has nobody to tell of a failure. `handOver`, written weeks after, swaps that list for the one of a frame that has gone. The room was in the list that went away, and the other had room for its own entries alone. Nothing in the types says that a list has a promise in it.

**What Happened**: Every page with an empty `<iframe>` ended the browser as it was reloaded, when the browser was started with `--disable-back-forward-cache` (GitHub #1297). Playwright and Puppeteer always start it so. No test of ours reloaded such a page in a browser that keeps none, and with the back/forward cache on, another path hid it. Playwright's own suite, run whole for the first time, had one page of the kind among 5,285 tests.

**Fix**: `handOver` asks for the room of `to`'s pending entries in the list that it takes, first, and may fail; its caller undoes what it had added. The test reloads the frame's page nine times over, and lets each allocation fail in turn.

**Takeaway**: **`AssumeCapacity` is a promise made elsewhere: write at the reservation what it is for, and at each swap, move or shrink of the list ask who still counts on it. And run the switches that the clients run.**
