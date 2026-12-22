# Architecture: A list that is copied before its walk still runs what left it meanwhile

**Date**: 2026-12-22
**Lesson**: Taking a list of callbacks out of its owner before running them protects the walk, not the callbacks. From then on "remove" finds nothing to remove, and an entry whose owner has freed what it runs on is run all the same.

**Why**: Two things can go wrong when callbacks change the list they are run from. The walk's own position can go wrong, which a copy cures. And an entry can become wrong: removing it is how its owner says that what it points at is going away, and a copy makes that sentence unheard. Where entries are garbage collected or counted (Blink's algorithm handles, WebKit's closures), running a removed one does something needless on live memory. In Crane an entry is a pointer and a function, and its owner frees the memory once `remove` returns.

**What Happened**: GitHub #819. "Run the abort steps" (DOM 3.3) took the signal's algorithms and ran them. A page with two `pipeTo()` calls on one `AbortSignal.timeout()` signal ended the browser, in the release build too: the first pipe's algorithm calls the sink's `abort()`; a timer has no script below it, so that callback ends with a microtask checkpoint; there the second pipe finishes with its source's error, removes its algorithm in vain and frees its state; the walk then ran the algorithm on it (a read at address 0x10). The seam's own comment said that the walk would run what it had taken, and one owner of six had been written for that.

**Fix**: The steps walk the list where the signal keeps it, by an index of how many have begun. Removing looks from that index on, so what is removed is not run and what has begun is not found. Nothing is added, because the signal is aborted before its steps begin; the code says so with the standard's step. The signal, and the signals whose steps come after its own, are held until the walk is over. An owner whose memory goes asserts that it has left the list.

**How to test it**: algorithms that write their names, one of which removes itself, one before it and one after it, by both ways of removing; then the page, with a timer in the place of script, because script on the stack hides the checkpoint.

**Takeaway**: **When callbacks can change the list they are run from, decide what a removed entry means before you copy the list. If removing is what makes freeing safe, the walk must honour it: keep the list with its owner and walk it by position.**
