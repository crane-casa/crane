# Testing: A Short Way That Asks Who Watches Is Run Against Itself, Forced the Long Way

**Date**: 2026-12-22
**Lesson**: A fast path that is allowed only while nobody can tell is tested by the same random calls on two trees, one of them forced down the general path by the very question the fast path asks, with everything script can see written out as text after each call.

**Why**: Such a path is wrong where its author did not think of a watcher. A test for each watcher the author did think of repeats the list the code was written from.

**What Happened**: The nodes of a parsed list are made and linked as one list unless something would see each by itself (GitHub #651). The path had tests for a custom element, a mutation record, a slot, a range and a node iterator. What it lacked was a test that could find a sixth. Crane already has a condition that switches the path off without changing what the page sees: a DevTools agent that records each new node. So a test installs a stand-in agent that answers "yes, I record" and does nothing, for one of two worlds, and runs 400 random sink calls in both.

**Fix**:

1. One random generator a world, with the same seed, so both worlds make the same calls: innerHTML, outerHTML, insertAdjacentHTML on any element, a shadow root, a template; markup with and without what the fast path takes.
2. New ranges and iterators at random places before some of the calls; one MutationObserver over everything.
3. After each call `state()` writes one string: the markup of each tree, the mutation records with their nodes' places, what each slot holds, each range's and iterator's boundary, what each id finds, the live collections, the custom elements' log. The first line that differs names itself in the failure.
4. Count the short way (a test hook on its append): the test fails when too few calls took it, and when the forced world took it once. Without that a wrong condition that switches everything off passes.
5. Beside it, one test of each watcher alone with the values the standards give, so that both ways being wrong together is seen too.

**Takeaway**: **Force the long way through the short way's own condition, and compare all of what script can read after each random call; count both ways, or the test can pass without having run either.**
