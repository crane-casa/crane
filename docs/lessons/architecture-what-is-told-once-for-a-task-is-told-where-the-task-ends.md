# Architecture: What is told once for a task is told where the task ends, not where a part of it is timed

**Date**: 2026-12-24
**Lesson**: A measurement that is there already is the cheap place to hang a new report on. Before that, count how often it comes for one of what the report is about. Long Animation Frames takes the time of a task once for each root of a page's origins, and the time of a script or of an event's listeners by themselves; a report of a long task that is hung on "record task end time" comes once for each of these.

**Why**: A frame's timing is a document's (its nearest root of the same origin), and a task is the event loop's. In a page of one origin the two are the same number, so tests of one page see one report. With a frame of another origin, or an event that is dispatched in the middle of a task, one task has several ends.

**What Happened**: Long Tasks (GitHub #58) told a page of a task where `dom.frame_timing.recordTaskEndTime` has its two moments, so that no task costs another reading of the clock. All of its tests passed. `longtask-timing/containerNames.html` then failed in some runs: beside the task of a frame's script came one for the same 60 ms whose culprit was "unknown", the frame's `load` event, which has a time of its own inside the task that fires it.

**Fix**:
1. Who takes the time of a whole task says so when it begins (`long_tasks.taskBegins`: the event loop, an update of the rendering, an input event) and when it is over.
2. What ends inside is a part (`partEnded`) and is not told; where nobody takes the time of the whole - a timer's task while a frame is open - the script is all of it, and is told.
3. The test has all three in one page: a script of another origin's frame that dispatches an event whose listener is slow, one that is slow itself, and a timer; and it counts the entries, not only finds one.

**Takeaway**: **Ask of a hook how many times it runs for one of the things you count. A test that looks for the entry it wants does not see the second one: compare the whole list.**
