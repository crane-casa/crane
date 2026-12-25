# Debugging: Log what a page changed before each long read of a size

**Date**: 2026-12-25
**Lesson**: A profile says that a layout of the whole page took the time. It does not say what the page did to need one. A script that notes every change of the document, and says them at the next read of a size that took long, names it in one load, in Crane and in Chrome beside it.

**Why**: A change costs nothing when it is made. It is paid for at the next read, in another function and often by another script, and the profile shows only that one.

**What Happened**: On a recorded load of a page of components (GitHub #1121), eight reads of a size took 578 ms in Crane and 97 ms in Chrome. The call trees had styles and layouts of the whole page in them, and nothing of their cause. The log had it at once: before five of the eight a frame had come or gone, or a sheet had come. It also had something that was not the cause. A `<style>` element of 38 letters stood before three of them, and was reported as the culprit; on a copy of the page, with one kind of change at a time, it took 0.8 M instructions, the frame beside it 238 M (#1319), and an `@keyframes` in another sheet 949 M (#1318).

**Fix**:

1. Before the page's own scripts run (`Page.addScriptToEvaluateOnNewDocument`), wrap what changes the document: insertions and removals, attributes, classes, `style`, `innerHTML`, rules of sheets. Each notes a short name of what it did, such as "insert iframe into body" or "attribute class of a host", and counts it.
2. Wrap the getters of sizes and places. One that took longer than some milliseconds keeps its time, the line of the script that asked, and the changes since the last such read.
3. Run it in both browsers over the same recorded load, and look for the reads that only one of them has.
4. Try each kind of change alone, on a copy of the page, and count instructions. What stands in the list is what happened before the read, not what the read was long for.

**Takeaway**: **Ask what was changed, not only what was done again for it, and try each change by itself before you name one.**
