# Architecture: A per-call cache's table belongs to an owner that outlives the calls, emptied by an epoch

**Date**: 2026-12-19
**Lesson**: A cache made for one call pays its allocation, its growth and ReleaseSafe's fills on every call, and on a call whose keys are all new that is its whole cost. Keep the table on the object that outlives the calls, empty it between calls by bumping an epoch stamped in each slot, and bound what it keeps.

**Why**: Every per-call allocation in a safe build costs more than its bookkeeping. std's `alloc` and `free` write 0xaa over every byte, and a grown table is zeroed besides, so a grown table is filled three times. The growth happens on every call, because nothing survives it. An epoch stamped in each slot empties the table with one increment, so a kept table costs nothing to reset.

**What Happened**: Lane has2 (GitHub #636) measured #622's per-query :has() cache on a 250-card page (two-point counts on linux-2 against #622's parent).
- The cache was made per query, grown 16 -> 64 -> 256 -> 1,024 slots, and freed at the query's end.
- A query whose 250 anchors were all new read +72 K instructions (+6.3%), about 290 an anchor. Of that, 25 K was memset: three fills of each grown table, plus 0xaa over the last table and over the cache itself when they were freed.
- A closest() that asked one :has() read +1.6 K a call (+6.5%): the cache was made, filled once and freed for a single answer.
The fix moved the table onto the document's query caches. Each query bumps the table's epoch, and the slot's epoch sits in what was padding. The table is kept up to 1,024 slots (32 KB) and taken raw when grown. After the document's first such query, nothing is allocated or filled. The two lookups that remained were calls, and one returned its answer through memory. Making them inline left about 70 instructions an anchor. The results:
- all-new: +1.5% (qsaanc) and +1.4% (`:has(.nope)`), down from +6.6% and +6.4%; integrator ruling has2-8 accepted the residual;
- the closest() call: +0.5%;
- the reuse cases: 3.5% to 4.7% below #622;
- the subject-only query: 0.3% below #622's parent, once the cache check moved into the caller.

A second finding came out of the same measurement. The issue's all-miss selector, `.card:nth-child(2 of :has(.badge)) .title`, is a reuse case on a page that has badges: the badged card recounts its siblings from kept answers, and #622 read 2.7% fewer instructions there. With `:has(.nope)` instead, nothing was recounted, and the selector reproduced the cost. Count a case's hits before calling it all-miss.

**Fix**:
1. For a cache that lives as long as one call, measure the call that cannot win: all-new keys, and a run of one key.
2. Give the table to an owner that outlives the calls: the document, the Browser, the engine. Reset it per call with an epoch. A slot is empty unless its epoch is the current one, and a wrap zeroes the table once.
3. Bound what is kept, with the reason at the constant: the largest table that one growth reaches for a typical call. Free a larger one at the call's end.
4. Take a grown table raw and zero it once, instead of letting the allocator fill it and fill it again on free.

**Takeaway**: **A table made per call is paid for on every call. Keep it on the owner that outlives the calls, empty it with an epoch, and bound what you keep.**
