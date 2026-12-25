# Performance: What every window of a page is told is measured with 600 of them

**Date**: 2026-12-25
**Lesson**: A step that a standard has for "each window of the page" costs its price once for each frame, and a news page has 600 frames that nobody sees. Make nothing for a window in which nobody asked: keep what there is to say, and make the object for the one who asks.

**Why**: Most frames of a page are an advertiser's pixel. They have no observer and no script that will ever look, and the standard's steps go over them all the same: Long Tasks 4.1 tells every window of a page of each long task. Blink has a page's other sites in other processes, so one of its processes has few of them. Crane has them all on one thread.

**What Happened**: Long tasks were told from December 24 on (GitHub #58), and every web test passed. A page of 600 empty iframes then waited 9 ms after each task of 55 ms, and 25 ms after 150 of them, where Chrome waits 1 ms: each task made 600 PerformanceLongTaskTiming objects, wrapped each, and kept each by a private property of its own name on that window's `performance`. V8 makes a new map for every new name, and goes through the object's earlier maps to do it. Three hundred long tasks and frames left 75 MB. It came up on npr.org, which has 580 frames after its load: a profile of the page had a third of the thread's time in `Map::TransitionToDataProperty`, in the first 200 long tasks, after which a window's buffer is full and the cost is gone (GitHub #1460). No web test has more than a few windows, and no benchmark page has an iframe.

The same page showed a second one. An update of the rendering goes over the documents of a page about thirty times, once for each step, and asks each whether it is still shown, for script runs in between. The answer was looked for by an id in the list of the Browser's navigables, so thirty steps for 600 frames looked at five million of them: 24 ms for a frame in which nothing happens, where Chrome needs 7 (GitHub #1461).

**Fix**:

1. The timeline of a window in which no observer asks for the kind keeps a record of a few words (`performance_timeline.queueRecord`), and makes the object when `observe({ buffered: true })` or `getEntries()` asks (`makeObjects`). A page cannot tell the two apart.
2. For a page with N frames: `<iframe></iframe>` written N times and a frame loop that does nothing, with N at 0, 100, 300 and 600. The processor's time for one frame must grow with N, not with its square, and is read beside Chrome's.
3. A Window has its navigable, and its realm names it (`runtime.ContextData.navigable`), as Blink's DOMWindow has its frame: whether a document is shown is a few loads. Look for a thing by its id where you were handed only the id, never where you were handed the thing.
4. A property for each thing that an object keeps is for an object that keeps a few: V8 keeps the name for good as well. A list whose owner traces it (`performance_timeline.KeptEntries`) is for the rest.

**Takeaway**: **Before a step that goes over the windows of a page lands, run it on a page with 600 of them.**
