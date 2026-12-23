# Performance: Count the neighbours of a path you widen

**Date**: 2026-12-23
**Lesson**: When a short path takes in a case it used to refuse, the cases beside it pay for the new setup. Count them, not only the case.

**Why**: A refusal is one cheap question. Taking the case in means preparing for it, and it is easy to put the preparing where the question was. Then every call that comes near the case prepares, and finds that there was nothing to prepare for. The case itself is measured, because it is what the change is about; the calls beside it are measured by nobody.

**What Happened**: The direct attribute writers refused an attribute that a MutationObserver observes, by a walk up the ancestors: does anybody want this record? ecc88898a (GitHub #662) took the case in. In a document where any node was ever observed, a write now made the list of the observers first, room for four with the records they get, and then walked the ancestors to fill it. An observed write went from the generic callback to the direct one, a clear win, and its row said so. Every unobserved write in such a page took 250 instructions more. Six rows of the suite went up by 5 to 13 percent, all of them named `-used`: the page of those rows has an observer on another part of it, as most real pages do. The lane had counted its own cases only. Another lane found the rows, after the train had been frozen.

**Fix**: The question comes first again, and its answer is the node where an observer was found, from which the list goes on (`firstObserved`, src/dom/mutation_observer_algorithms.zig). A change that is heard of still walks its ancestors once. The test counts how often the list is made: never, for eight kinds of change that nobody hears of (tests/html/evt657_r16_unwatched_write_test.zig).

Before a hand-in, count the whole suite between the base's console and the tip's. It needs no quiet host and takes about twenty seconds a page:

```bash
perf_bench count --suite=perf/suite.json --root=perf --out=out --at-once=3 <base console dir> <tip console dir>
```

**Takeaway**: **When you widen a path, keep the old question in front of the new work, and count the case next door: the page that has the thing somewhere, but not here.**
