# Architecture: What is told once for a task needs the task's own ends

**Date**: 2026-12-24
**Lesson**: A measurement that is there already is the cheap place to hang a new report on. Before that, ask two things of it: how often it comes for one of what the report is about, and whether it ends where the standard has the thing end.

**Why**: Long Animation Frames takes the time of a task for a root document, and the time of a script or of an event's listeners by itself where no frame is open. A task is the event loop's. In a page of one origin, that loaded long ago, the two are the same number, so tests of such a page see one report for one task.

**What Happened**: Long Tasks (GitHub #58) told a page of a task where `dom.frame_timing.recordTaskEndTime` has its two moments, so that no task costs another reading of the clock. All tests passed, and two things were wrong.
1. A task in which something was timed by itself was told of twice, once for the part (a frame of another origin whose listener fires an event at the page above).
2. `longtask-timing/containerNames.html` failed in 2 runs of 36, with "observer failed to find any entries". The entry was there, named "multiple-contexts": when all of a frame's bytes had come, its long script and its `load` event ran in one task, and the page above hears of that load. Chrome's parser gives way after a long script, so there the load is another task, as the standard says.

**Fix**:
1. Who takes the time of a whole task says when it begins and when it is over (`long_tasks.taskBegins`, `over`: the event loop, an update of the rendering, an input event). What ends inside is a part and is not told.
2. Where a step that the standard queues runs in the task at hand, a task that was long already is told of there (`long_tasks.another`).

**How it was found**: The failing page's message named no reason. A page that keeps every entry it is told of, opened forty times from a server on the loopback beside Chrome, gave the wrong name in 8 of 40 and the right one in 40 of 40.

The first two tests written for the repair were green without it, and only their red runs said so: a frame with a `srcdoc`, a `blob:` address or an answer that is whole at once is parsed in a task of another kind. The third has a server that sends a document's beginning, and its last bytes in one packet with the body's end once the test lets them go.

**Takeaway**: **Count what a report says over many runs, and print all of it: a test that waits for the entry it wants says only "not found" about one that came with another name. And believe a red only from its log.**
