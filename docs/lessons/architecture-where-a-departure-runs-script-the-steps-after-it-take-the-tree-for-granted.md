# Architecture: Where a Departure Runs Script, the Steps After It Take the Tree for Granted

**Date**: 2026-12-25
**Lesson**: A step that runs script where the standard runs none leaves every later step of the standard's algorithm with questions that it has already answered. Ask them again after it.

**Why**: The standard's algorithms are written for the places where script can run. "Insert" asks its questions once, since between them and the link nothing of the page runs. A departure that fires an event in between makes each of those answers old, and the text that one follows step by step does not say so.

**What Happened**: A frame that leaves the page has its document hear `pagehide` and `unload` in the middle of "remove", as in Firefox and Safari; HTML fires nothing there. The departure was written down at the place that fires them (src/dom/navigables.zig), with the reason and the tests that need it. "Insert" step 7.1 takes a moved node out of its old place, step 7.3 links it before the reference child. A handler that removed that child ended a release build at the assertion in the link (GitHub #1532). The 19,000 files of the web tests had not shown it, nor 240 loads of recorded sites that were left in their middle: a page of our own did, that moves, removes and reloads frames whose handlers do the same.

**Fix**: The node leaves its old place before anything else is asked for or written, and then the validity of the call is asked again (src/dom/mutation.zig `askAgain`), with the exceptions of the browser that does the same. The test holds 21 calls with 14 handlers against that browser, and changes trees at random from handlers in handlers. The same program runs in the other browsers first: two mistakes in it, which would have read as Crane's, were found there in a minute.

**Takeaway**: **When a departure runs script, list every algorithm that calls the step and, for each, what it asked before it and uses after it. And write the page that does the thing to itself: a handler that does again what called it.**

## Addendum, 2026-12-26: whether it will run is a question too

The repair asked whether a frame is in the node that moves, and asked the rest again only where one is. It looked among the frames of the node's document. The random test met the case that this leaves out a day later, in one run of some hundred (GitHub #1604): two frames leave with one tree, a handler of the first has another document adopt the tree, and the second, which is still to hear that it leaves, is then a frame of a document that has none.

**Takeaway**: **Ask the thing that will run the script, not the place where it usually is. And let a Debug build end where script runs in a step that said it would not: that needs no unlucky page, only any page.** The check (src/dom/mutation.zig `Unheard`) finds the old mistake in the first few seeds, where the broken tree took hundreds.
