# Architecture: A step that waits for a promise keeps its object by the promise, not by a handle

**Date**: 2026-12-22
**Lesson**: Host steps that react to a promise script made must keep the object they run on for as long as the promise can still settle, and no longer. A strong handle says "for ever" when nobody can settle it; a link from the promise says exactly that.

**Why**: "Upon fulfillment of `pull()`'s promise" runs on the stream's controller, so the controller must be alive when script settles the promise, and script may have kept nothing but what settles it. Crane's reaction therefore held the controller by a hold of its own - a root. For the promise nobody can settle (`pull() { return new Promise((r) => { this.go = r; }); }` and the stream dropped) the root held the controller, the controller its source, the source the promise: a ring with a root in it, there until the realm's end. The browsers have no such root: Blink's reaction is a garbage-collected object that traces what it runs on (a ThenCallable's Trace), so the promise leads to the reaction and the reaction to the controller, and a ring of links goes when nothing outside it leads in.

**What Happened**: Lane str652 (GitHub #652) counted 500 streams of each kind after a full collection. start(), pull(), write(), transform(), flush(), cancel() and abort() whose promise nobody could settle each kept their stream, and so did a tee until its source closed, and a pipe (its four objects held by four handles) for as long as no chunk came.

**Fix**: engine.reactToPromiseFor: the reaction's own JavaScript object (its function's data, which the promise reaches) keeps the object's wrapper in a field. No handle, no list, nothing to give back: the step that runs has the object in the engine's own scope, a promise the collector takes takes both. Then the holds above it went too:
- an algorithm's object is what its steps run on, so one pointer is both the data and what is kept, and the steps' record is gone;
- a tee and a pipe need nothing of their own once their streams, reader and writer lead to each other (engine.traceEachOther): what can still move either end keeps the whole;
- what is left to hold is what no link says: a chunk on its way through a microtask, and a pipe whose signal can still end it.

**How to test it**: both sides, always. A count of objects after a collection for every algorithm shows the root is gone; script that keeps only what settles the promise, a collection before and after every step, shows the link is there.

**Takeaway**: **Before a host step holds its object, ask what can make the step run. If the answer is an engine object - a promise, a function - hang the object on that, and let the collector work out when neither can happen any more; a handle is for what only the host's own queues can reach.**
