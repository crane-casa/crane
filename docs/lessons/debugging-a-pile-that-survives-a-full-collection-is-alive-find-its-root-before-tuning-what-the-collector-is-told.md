# Debugging: A Pile That Survives a Full Collection Is Alive

**Date**: 2026-12-22
**Lesson**: When a workload's objects are still there after a forced full collection inside the same task, something holds them. Find that root first. Telling the collector better sizes only changes when it runs, and it cannot free what is reachable.

**Why**: Two different faults look the same on a memory row: a collector that runs too rarely (garbage waits) and objects that are reachable (nothing to collect). The first is a question of what V8 is told, the second of who holds what. A forced full collection in the middle of the task tells them apart in one run: garbage goes, a held pile stays.

**What Happened**: `streams.reader` makes tens of thousands of streams in one task and drops each at once. It settled at 336 MB and kept 91 MB after a collection (GitHub #652). A day went into the size Crane tells V8 for each wrapped instance and into when the wrapper map is rebuilt; both moved the figure and neither explained it. The cause was a reaction per stream: Streams 4.9.4 step 11 reacts to startPromise, the reaction held the controller until its microtask, and no microtask runs before the task ends. Every stream of the task was alive. Leaving out the reactions whose steps nobody can observe (a stream closed or errored in start()), and letting a cleared controller go before its microtask, took the row to 14-19 MB settled and 9 MB collected.

**Fix**:
1. Force a full collection inside the task, at the workload's own scale, and count what is left (`tests/v8/collect_now.zig`; live instances, not megabytes).
2. If the count falls to nearly nothing, the pile was garbage: look at what the collector is told and when it runs.
3. If the count stays, list the holders of one such object: strong handles, reactions waiting for a microtask, records on a realm's list. A hold that ends "at the next microtask" lasts for the whole task.

**Takeaway**: **A pile that survives a full collection is alive: name its root before you change any figure the collector reads. And a hold until the next microtask is a hold until the end of the task.**
