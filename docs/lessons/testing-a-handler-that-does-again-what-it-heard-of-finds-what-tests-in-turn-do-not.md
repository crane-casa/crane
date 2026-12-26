# Testing: A Handler That Does Again What It Heard Of Finds What Tests in Turn Do Not

**Date**: 2026-12-25
**Lesson**: Write pages whose handlers do again, at random, what the page has just done, and end the browser in their middle. Tests that do one thing, let it settle and then ask pass over exactly the places where script comes back in.

**Why**: A test of an API calls it, waits for the event and compares. Its handlers only write down what they heard. So the engine's steps run from their first to their last, one after another, and what they read at the start is still true at the end. A page does not wait: a router navigates from the event that told it of a navigation, a widget removes itself from its own blur, an advertisement moves its frame from the frame's pagehide. The steps are then in one another, and everything that one read before the event is old after it. Ends are the same: a test ends its page, its Browser and its profile together, when nothing is under way; people close one tab of ten while it writes.

**What Happened**: One evening's hunt, on a release build that had passed 10,000 unit tests of `src/html` and 19,000 files of the web tests, found three ways for a page to end the browser that nobody had filed:

- a frame whose own `pagehide` changes the tree under the call that moves it (GitHub #1532): an assertion at the link;
- a tab that closes while its worker has a Cache Storage call or a write to IndexedDB in the storage thread's queue (#1536): that thread wrote into a heap that was gone;
- a page that navigates again in `currententrychange` (#1537): "commit" read a record that the new navigation had let go of.

Each came within minutes of the page that does it, and each time that the page ran. 600 runs of fifty recorded real sites, closed and left in their middle, met the second one once.

With the three repaired, the same pages went on: a tab closed while its worker calls `cache.put()` ended the browser after 4 to 16 tabs (#1568). And on a Debug build, whose checks name what a release build passes over in silence, they found that a port which nobody holds loses its messages at the next collection, 2,988 of 3,000, in every release so far (#1544). No page would have said so, and no test did: a test keeps its port in a variable.

**Fix**: How to do it, in the order that worked:

1. Write the page, not the test: every API of an area in a loop, and in each of its handlers one of the same calls again, drawn at random, three or four deep. Ten such pages took an hour.
2. Drive a build with them over the DevTools protocol: close the tab in the middle, go on to another page, back and forward, ten tabs closed one after another, the end of the browser. A run is a few seconds; the seed says what the driver does. `tools/page_hunt.zig` has the pages and does all of it. A release build first, for what users meet; then a Debug build, whose guards say more, and one with ThreadSanitizer.
3. A crash report names the line. Read the step before the event and the step after it, and then the whole file for the same shape: a pointer, a count or an answer that was taken before script ran and is used after.
4. Make the test certain. The first test of #1537 passed without the repair: the new navigation's record had taken the memory of the old one. Ask what else could lie at that address, and write the case where nothing does (there: `stop()`, which ends a navigation and begins none).
5. A finding that ends in a rule of a standard ("must not be garbage collected while") is one of a class. Ask the rule of every kind that has it, in one page, in the other browsers too: of 44 kinds of object two were wrong, and the table says so for the next one (docs/kept-objects.md).
6. Hold what the handlers may do against a browser that runs them at the same places: a table of the ways in by the things that a handler does. And run the same random program in the other browsers first. It found two mistakes in the program, which would have read as Crane's.

**Takeaway**: **For every step that fires an event or calls back, ask what a handler that calls the same API again does to the steps around it. Then let a page do it a thousand times: it is cheaper than being right about the answer.**
