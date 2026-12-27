# Architecture: Fewer Full Collections Show What Nobody Told the Engine

**Date**: 2026-12-27
**Lesson**: A full collection that comes too often frees native memory that the engine was never told of. Before a change makes them rare, measure what pages hold whose objects have large native bytes behind them and are alive between two tasks.

**Why**: The engine decides when to collect by the bytes that it knows. A `Response` is a wrapper of a few dozen bytes for V8, with the whole body behind it in Crane's own heap. A young collection that comes while the body is being read finds the response alive. It is old from then on, and only a full collection finds it dead, however short its life was.

**What Happened**: A page that makes many array buffers had a full collection for every 12 MB of them. Counting the buffers in what brings the next young collection took those away: `fetch.loopback-stream` went to 0.67 of its instructions and `streams.body-pipe-to` to 0.69. In the same table the second one held 161 MB for 34. A page that read 400 bodies of 8 MB as streams held 1.1 GB at the most for 217 MB. The bodies' bytes had been freed by the full collections that the array buffers brought on, which had nothing to do with them. And a page that never reads its bodies had shown the same hole for as long as there were bodies: no collection at all, and all of them held.

**Fix**:
1. Read the memory of the rows that a change of the collector's pace makes cheaper, before the instructions: they are the rows whose collections are gone.
2. Run the case in which something native is in use between two tasks, with a size that shows (a body of 8 MB, not of 2 KB), and more of them than fit: a level that stays is an answer, one that grows is another.
3. Tell the engine what an object holds outside of its block (`outsideBytes` on a field's type of its internal state, or `engine.instanceStorageChanged` when it changes), and let go of bytes that nobody can read any more.

**Takeaway**: **An account that is too coarse can do another account's work. Take it away and you see what was never counted.**
