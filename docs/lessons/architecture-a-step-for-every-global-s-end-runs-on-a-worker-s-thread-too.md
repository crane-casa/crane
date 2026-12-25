# Architecture: A step for every global's end runs on a worker's thread too

**Date**: 2026-12-25
**Lesson**: `installGlobalTeardown` says when a step runs - as the global goes - and nothing in the name says where: a worker's global ends on the worker's thread, and what the step reads of its Browser is the window agent's.

**Why**: A step is written for the object in front of you. GitHub #1368's keeps the media query lists that have a listener, which only a Window has, so its comment said that the list is "read and written on the window agent's thread", and it was installed as the other keeps are. Those keep their objects by realm, or in a store with a lock. This one walked one list of the Browser's, and each worker's end walked it beside the page and beside the others.

**What Happened**: Every test of the change was green, the whole suite, `test-verify`, the comparison of the worklist and the race checker on the tests that changed: none had a page with a kept list and a worker that ends. A shop's recorded start page has both, and one of its first two loads with the release build ended the browser: "assertion failed at dom:live_range_list.zig in endWalk". The fullscreen step had done the same six weeks before.

**Fix**:

1. A step that is for Windows alone says so where it is installed: `installWindowTeardown` beside `installDocumentOnly`, and `runWorkerEnd` passes them by.
2. The list checks its reader. `dom.browser_state.checkWindowAgentThread(scope, "kept media query lists")` costs nothing in a release and fails in a Debug build on the first read from another thread, whatever the timing: any test with a worker would have said it.
3. The test ends eight workers together, with a frame and with a page that have such lists.

**Takeaway**: **When a comment says "on the window agent's thread", write the check that says it in the same change; and before you install a step for an end, ask on whose thread each kind of end runs.**
