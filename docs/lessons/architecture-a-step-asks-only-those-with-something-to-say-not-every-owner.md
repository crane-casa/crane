# Architecture: A step asks only those who have something to say, not every owner there is

**Date**: 2026-12-22
**Lesson**: A safe point that walked every document's storage was right and cheap with one document. It runs once more for each document among the dead, so a page that removed frames paid documents times documents.

**Why**: Two facts that live in different files multiplied. `refcount_teardown.releaseDead` stops before each dead Document, because its release may run anything, so a collection with forty dead documents takes forty steps. Each step opened and closed the storage of every prepared element of every document of the Browser (`prepared_elements.openStorage`). And there was a storage in every frame: the browser makes a frame's first document with createElement's own algorithm, which prepared the next html, head and body.

**What Happened**: `document.createElement()` keeps dead elements' blocks with their document (GitHub #650). Its own rows, its tests and a page with many kinds of element were all measured with one document. The cost pair showed `frames.srcdoc-load` at 1.12 of the instructions and 1.33 of the peak memory, in five launches of seven, which looked like the placement of a collection. A run of that row alone showed nothing: the row before it in the page had left the documents. Profiled in the order of the page, 1,000,000 instructions for each frame were `memset` (a list on the stack, filled for storages that held nothing), `releaseDead` and `giveBack`.

**Fix**:
1. Those with something to do are on a list, joined at the first change and left when nothing is kept (`DeadStorage.Busy`): the step walks the list, and one that never held anything is on none.
2. What a thing gives back at an idle turn it must give back when it leaves the list too: the idle turn walks the same list.
3. Nothing is prepared for a kind an owner has one of (an html, a head, a body, a title).
4. The test counts: how many storages are opened while two hundred documents stand and one of them works, and while forty die at once (tests/html/node650_many_documents_test.zig).

**Takeaway**: **Before a step walks all owners, ask how often the step runs and how many owners the worst page has, and multiply. Measure a new store of anything with a thousand owners that hold nothing, and a row in the order its page runs it.**
