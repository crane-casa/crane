# Performance: Count a Row Behind Its Page's Other Rows Before You Say That It Costs the Same

**Date**: 2026-12-27
**Lesson**: A collector's limits are what earlier work left behind. A benchmark row that is run alone in a fresh page can cost the same over any stretch, and 18 percent more in the page where the suite has it.

**Why**: V8 begins with room for 64 MB. Its first full collection replaces that by what lives plus 8 MB plus the young generation, and each full one sets it there again. A page that makes and drops array buffers reaches that limit before its young generation is full, so once it has had one full collection it has nothing but full ones. Which side of that a row is on, the rows before it decide.

**What Happened**: `encoding.encode-long` read 1.10 in instructions and 1.26 in cycles in a pair of the suite. It looked like the query rows of the day before, whose collections had only moved into the ten samples: alone in its page the row cost 0.995 over two hundred runs, with 65 young collections for 66. Counted between the suite's own marks it had 4 to 5 full collections in ten samples, and none of the young ones that had been blamed. Behind its page's other rows it cost 1.16 over a hundred runs and 1.18 over four hundred, with a full collection in every second run.

The cause was a rule of ours: V8's task of a young collection, which it posts at 80 percent, waited until the event loop had nothing else to do. A page that always has its next task queued never came to that. Before, that task had come at 60 MB of buffers, just below the first limit of 64.

**Fix**:
1. Run the page's rows before it first, in their order, with a fixed number of warm-up runs, and take the difference between two counts of the row's own runs. A warm-up by time gives each launch another number of runs, which hides a sixth.
2. Count the collections between the suite's marks, launch by launch: `perf record -c 1 -e mem:<address>:x:u` on `v8::internal::ScavengerCollector::CollectGarbage`, on `v8::internal::MarkCompactCollector::CollectGarbage`, and on a function that a mark in the harness calls (`crypto.getRandomValues`).
3. V8's task has its turn at the end of any turn of the event loop again, and not only when the loop waits (src/runtime/engines/v8/v8_wrapper.cpp, v8_Isolate_YoungCollectionWhenFull).

**Takeaway**: **"The collections only moved" is a claim about every state of the page. Count it in the state that the suite has, not in the one that is easiest to run.**
