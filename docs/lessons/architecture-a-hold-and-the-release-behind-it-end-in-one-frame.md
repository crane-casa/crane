# Architecture: The hold of an object ends in the frame that releases it, behind nothing

**Date**: 2026-12-24
**Lesson**: A function that keeps an object's wrapper alive for its own length, while its caller releases the object afterwards, leaves a gap between the two in which a collection may end the object first. The function takes the object instead, and does both.

**Why**: An event that the browser fires has two ways to end: its caller's `releaseIfUnwrapped` when no script had a wrapper of it, and the collector's when one did. While something holds the wrapper only one of the two can happen. The moment the hold ends the wrapper is garbage, and any allocation on V8's heap may collect it and queue the object's end, while the caller still has the pointer and is about to look at it.

**What Happened**: Round 51 of lane evt657 replaced the strong handle of a fired event by a hold in the dispatch's native frame (`engine.FrameHold`). The first version had the hold in `dispatchTrusted`, and the makers (`fire()`, a port's message, a worker's) released their event after it returned, as they always had. With the strong handle that was right, since the handle lasted until the task's end. With the hold it freed an event twice when a collection came between the two: rare enough that no suite showed it, and plain on paper.

**Fix**: `dom.fire_event.dispatchForgotten(target, event, how)` TAKES the event: the hold stands in its frame, the release is its last step, and nothing that can allocate is between them. The callers that read their event afterwards (`dispatchTrusted`) keep the handle. A Debug build refuses a hold that is left out of order or moved.

**Takeaway**: **Shortening a hold moves the point where the object may end: find every reader and every release behind the new end, and put them inside.**
