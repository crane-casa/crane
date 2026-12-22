# Testing: A WeakRef proves a collection only in a later task, and only a full collection clears it

**Date**: 2026-12-21
**Lesson**: A test that says "after the object is collected" must first assert that it was. Two habits stop the collection without a word: `deref()` keeps its target alive until the current task ends, so a `TestUtils.gc()` in the same task cannot take it; and garbage that dies young brings only young collections, which never clear a WeakRef.

**Why**: ECMAScript's KeepDuringJob holds what `deref()` and `new WeakRef()` touched until the job's end (ClearKeptObjects). V8's scavenger treats a WeakRef's target as strong, so only a major collection clears it, and a major collection comes from a growing old generation or an explicit request.

**What Happened**: GH #739, a Response collected while its body arrives.
- The browser test allocated 20,000 short-lived objects a turn, 2,000 times. Eight of eight tests were red on the tree without the fix - with "not collected", which says nothing about the bug. Read as a red, it would have passed the check by name.
- The WPT test polled `ref.deref()` and then called `garbageCollect()` in the same task, 200 times. It failed on the base and on the fixed branch alike.
- With garbage kept for eight turns, and a timer between `deref()` and the collection, both tests failed on the base with the closed connection and passed on the branch.

**Fix**: Loop as: deref, wait for a timer, collect, deref. Without TestUtils, keep each turn's garbage for several turns. Assert "collected" on its own, before the claim.

**Takeaway**: **Read what a red says, not that it is red: a test that never reached its own precondition fails on every tree.**
