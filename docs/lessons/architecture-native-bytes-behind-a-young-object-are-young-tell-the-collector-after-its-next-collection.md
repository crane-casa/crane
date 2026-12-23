# Architecture: Native bytes behind a young object are young - tell the collector of them after its next collection

**Date**: 2026-12-22
**Status** (2026-12-23, the same lane): the rule holds for the instances behind every other wrapper too - events, observers, lists (v8_wrapper.cpp "What the instances behind non-node wrappers hold"). There V8 had been told of each at its wrap and went on being told of the dead: 24 full collections for 1.2 million dropped events, none now, 2 in Chrome 160.
**Lesson**: An engine plans its full collections by what it is told lives outside its heap. Told of native memory as it is made, it counts garbage that its next young collection would have freed, and a page that makes and drops objects gets full collections only.

**Why**: V8's limit after a full collection is what lives, 8 MB, and the capacity of the young generation: it knows that its own young objects say nothing about what lives, and gives them room. It cannot know that of the bytes behind a wrapper. A page's first limit is 64 MB, so a fresh page never shows it; the second is 10 MB past what lives, and one young round of dropped divs (65,000 wrappers, 2 MB of V8's heap) was told as 9.4 MB of DOM with 2 MB of new wrapper anchors beside it. The limit came first, V8 began to mark, and a young collection that comes while V8 marks is a full one. That one set the same limit again.

**What Happened**: GitHub #837. `document.createElement` in a loop of 10,000,000 elements ran 104 young collections, then 50 full ones in a row, and an element's cost went from 1,480 to 1,938 instructions. After one forced collection the state began at once: 26 full and 0 young collections for 1,200,000 elements (Chrome 160: 5 and 20), 2,114 instructions an element. The performance suite measures the row on a page that has had no full collection, so no round had shown it; every page people have open has had one. The console from before the lane did the same.
What proved the cause was a page, not a trace: with an array of two elements made beside each div - half as many divs a round - the young collections came back at once (9 full, 54 young).

**Fix**:
1. Count the bytes of what script makes one by one, each with its wrapper, apart from the rest (`runtime.gc.ExternalMemory.made`), and tell the engine of them at the safe point after its next collection, young or full, when what died of them is gone.
2. Bound what waits (32 MB): what a page keeps is told in time, in one long callback too.
3. Leave everything else as it is: a parsed tree or a clone puts megabytes behind one wrapper, no young collection comes for it, and the engine has to hear of it at once.

**Takeaway**: **Measure a loop on a page that has already had a full collection, and count its collections by kind beside its instructions: a collector's second limit is not its first, and "every collection is a full one" is a state a page enters and does not leave.**
