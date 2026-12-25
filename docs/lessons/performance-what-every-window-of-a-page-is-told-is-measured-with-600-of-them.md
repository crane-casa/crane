# Performance: What every window of a page is told is measured with 600 of them

**Date**: 2026-12-25
**Lesson**: A step that a standard has for "each window of the page" costs its price once for each frame, and a news page has 600 frames that nobody sees. Make nothing for a window in which nobody asked: keep what there is to say, and make the object for the one who asks.

**Why**: Most frames of a page are an advertiser's pixel. They have no observer and no script that will ever look, and the standard's steps go over them all the same: Long Tasks 4.1 tells every window of a page of each long task. Blink has a page's other sites in other processes, so one of its processes has few of them. Crane has them all on one thread.

**What Happened**: Long tasks were told from December 24 on (GitHub #58), and every web test passed. npr.org has 580 frames after its load. Each task of 50 ms or more made 580 PerformanceLongTaskTiming objects, wrapped each, and kept each by a private property of its own name on that window's `performance`. V8 makes a new map for every new name, and goes through the object's earlier maps to do it. That was a third of the thread's time, and it made the next frame longer than 50 ms too, so that one had 580 entries as well: the page drew 9 frames a second where it had drawn 13 (GitHub #1460). No web test has more than a few windows, and no benchmark page has an iframe.

**Fix**:

1. The timeline of a window in which no observer asks for the kind keeps a record of a few words (`performance_timeline.queueRecord`), and makes the object when `observe({ buffered: true })` or `getEntries()` asks (`makeObjects`). A page cannot tell the two apart.
2. For a page with N frames: `<iframe></iframe>` written N times and a frame loop that does nothing, with N at 0, 100, 300 and 600. The processor's time for one frame must grow with N, not with its square, and is read beside Chrome's.

**Takeaway**: **Before a step that goes over the windows of a page lands, run it on a page with 600 of them.**
