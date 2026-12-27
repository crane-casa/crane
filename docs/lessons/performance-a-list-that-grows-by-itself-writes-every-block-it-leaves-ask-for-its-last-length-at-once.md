# Performance: A list that grows by itself writes every block it leaves - ask for its last length at once

**Date**: 2026-12-26
**Lesson**: Two rows took the same instructions as before and 6 to 7 percent more time. The difference was in the system: page faults, and three quarters of them belonged to no work at all. A list grew step by step, and a checked build fills each new block, and each old one before it goes back.

**Why**: Zig writes a pattern over memory that is `undefined`, in ReleaseSafe as in Debug: an ArrayList that has to grow gets a block of one and a half times its length, writes all of it, copies what it has, writes over the old block, and gives that back. A list that comes to eight megabytes has gone through some twenty others by then. Blocks of a megabyte and more are the system's own pages: each is zeroed by the kernel when it is first touched, and touched twice before an entry stands in it. In a count of user instructions a fill is next to nothing, for each writes many bytes.

**What Happened**: Each full collection writes down the nodes whose wrappers it found dead (GitHub #1417), 24 bytes each, some 340,000 of them in a page that keeps its last 100,000 nodes. The list let go of its block behind each collection. When the batch made full collections come at every 34th task instead of every 42nd, six million texts brought 198,000 page faults for 114,000, and the row read level in instructions, 2 to 3.5 percent more in cycles and 7 percent more in time.

`perf record -e page-faults -c 1` by symbol named `compiler_rt.fastMemset` for 145,000 of the 198,000. So the first thought, that the list has to keep its block from one collection to the next, was right for the time and wrong for the cause. It was built and counted first: 60,000 page faults, 15 percent less time, and 11 MB more just when the page held the most, because a kept block of eight megabytes is empty exactly then. What was taken asks for the block without the fill, in one piece as long as the last list was, and keeps half a megabyte at the most: 97,000 page faults, the rows 3 and 5 percent faster than before the batch, and nothing at the peak.

**Fix**:
1. When a row reads level in instructions and not in time, count `cycles:k` and `page-faults` before you look at the code. A row of the suite counts user instructions alone.
2. Ask who touches the pages first: `perf record -e page-faults -c 1`, sorted by symbol. A fill among the first lines is a block that grows, or one that is given back.
3. A list whose length is about known asks for all of it at once, with `rawAlloc`, and is written by who has something to write. A collection knows the length of the last one.
4. A list that is empty when the page holds the most is not kept at its length. One that is full then may be: it costs nothing there.
5. Count the peak with every repair that keeps something. By the kernel's own mark: a sample taken every so often misses it.

**Takeaway**: **Level instructions and more time is the system at work for somebody. Ask who touches each page first, and whether anything ever stood in it.**
