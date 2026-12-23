# Architecture: A store that reuses memory loses its order with every round

**Date**: 2026-12-22
**Lesson**: Memory that goes from the dead to the next living objects is only as fast as its neighbours are near. Every collection hands the dead back in an order of its own, so a store that is quick after one round can be slow after a hundred, with the same instructions.

**Why**: An allocator gives a loop blocks that lie side by side: the processor asks for the next line before the loop does. A store of dead objects gives back what a collector found, and a collector finds its dead a block of handles at a time, in its blocks' order and not in the objects'. Each round cuts the stretches of neighbours at another place, and nothing ever joins two of them.

**What Happened**: GitHub #650. A document's dead elements left their two blocks for its next ones, so that `createElement` in a loop asked the heap for nothing. The first console counted 300 fewer instructions an element (1,697 for 1,994) and nearly three times the cycles (2,269 for 830): each next element was written into a block drawn from anywhere among 100,000, 5.4 lines from main memory an element. The rule that a freed block must not come back at once, in an order an attacker knows, had been read as "draw every block".
Drawn as runs of sixteen neighbours, the next run chosen and asked for ahead, a fresh page was as fast as the heap. A page that kept an object between its elements was not: after a second, 64 elements made one after another lay on 59 pages where 2 hold them, and each cost 5.5 misses of the first table of addresses for 0.5. No row of the suite showed it, because each measures a page's first second.

**Fix**:
1. Draw runs of neighbours, not blocks: as many choices for whoever would guess, and the processor's own reading ahead works again.
2. Look at the order now and then instead of keeping it: one safe point in eight samples 64 neighbours, and when fewer than seven in eight are side by side, what waits is put back in the order of its addresses in one pass (a bit for each place a block can begin at). 30 instructions an element that time.
3. Count what the instructions do not show: lines from main memory and misses of the address tables, an operation, between two long counts (`perf stat`, 1 and 6 million operations), and how many pages 64 consecutive objects lie on.

**Takeaway**: **When memory is handed from the dead to the living, measure it after many rounds on a page that also keeps something, in cycles and in pages touched; the first second and the instruction count both say that it is fine.**
