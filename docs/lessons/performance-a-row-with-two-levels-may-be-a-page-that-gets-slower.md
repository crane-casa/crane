# Performance: A row with two levels may be a page that gets slower

**Date**: 2026-12-25
**Lesson**: Before a row that reads differently from launch to launch is put down to the collector's timing, write down each of its samples in the order in which they ran, for ten times as long as the row takes.

**Why**: The suite takes the middle of ten samples, after a warm-up of 200 ms, in a page that ran other rows before. A page whose work gets dearer after some seconds is in the one state in some launches, in the other in others, and changes in the middle of the row in the rest. The figures then lie between two levels, in both programs of a comparison, and look like noise.

**What Happened**: `dom.text-drop` read 1,500 to 2,200 instructions a text for weeks and was called "two levels of the collector's timing". One text by itself, counted in a page of its own, was 1,180. Sample after sample, the loop took 17 ms for its first fifty rounds and then 58, 11, 12 and 44 ms in turn, for as long as it ran. V8's first full collection, after some seven million nodes, sets a low limit for the next. From there on the collector was told that nodes which only waited for their callback's end were alive, so it ran a full collection for every few young ones; and each of these gave back to the heap the storage that the page's next nodes would have been written into (GitHub #1360).

The first repair brought the middle sample from 40 to 25 ms, with every test green. The fast state is 17. A trace of the figure's own fields at each report (what lives, what was made since, what is known to be dead) showed the same mistake on a second way: a young collection predicts nothing, so what it frees was paid for out of what had been predicted of those that wait, and a collection that found no more of these did not weigh them again.

**Fix**: `runtime.gc.ExternalMemory.waits` (what waits for a callback's end is told as dead) and `runtime.DeadStorage` (what waits for the maker's next ones stays while one of its last three periods made as many).

**Takeaway**: **Count the row alone, then the same row behind itself: `t`, `t.t`, `t.t.t.t`. If the fourth costs more than the first, the page has a state that it does not come back from, and that is a bug, not noise. A trace of the collections (young, full, and who asked for them) beside the storage's own figures finds it in an hour. And hold a repair against the fast state, not against the slow one: better by half is another cause still there.**
