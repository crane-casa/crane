# Performance: The end of an object, made short, waits for the next one's memory

**Date**: 2026-12-23
**Lesson**: A loop over objects that a collection found dead has work to hide its cache misses behind for as long as each end is long. Make the end a
tenth as long and every one waits for main memory: ask for the lines of the objects whose turn is some places ahead.

**Why**: A young collection comes once in some sixty thousand objects. Their records, States and blocks are colder than any cache by then. The
processor looks a few hundred instructions ahead: an end of 1,500 instructions overlaps its own misses with its own work, and one of 90 has nothing
to overlap them with.

**What Happened**: A `URL` object got a plain end (GitHub #829): 2,000 of the 6,900 instructions of `new URL(absolute)` went. Counted in loops of
30,000 to 230,000 calls each row was below Chrome 160 in cycles as well, and the merge message said so. Loops of 200,000 to 1,200,000 said another
thing: 3,372 cycles where it had been 3,117, with 2,000 instructions fewer. The counters named it: 3.56 fills from main memory a call where the
long end had 0.76 and Chrome has 0.89, and samples by load latency put them on the first read of the next object's record, State and text.

**Fix**:
1. Count cycles in loops long enough that the engine's start is no part of them, and that several collections are (here 200,000 and 1,200,000 calls,
   the difference taken).
2. Where instructions fall and cycles do not, count fills from main memory a call, then sample loads by latency (`perf mem` or `ibs_op`).
3. In the loop, prefetch what the end will read and write: the record 20 places ahead, what it names 15 and 10 ahead, its own block 5 ahead
   (`askAhead` in `wrapper_cache.zig` endPlainRun, `VTable.ends_ahead`). 1,875 cycles, for 60 instructions more.

**Takeaway**: **Instructions are a promise about cycles only while the memory is warm. When you shorten a loop over cold objects, count its cycles in
a loop as long as a page's, and ask ahead for the memory of the ones to come.**
