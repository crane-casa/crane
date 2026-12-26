# Workflow: Read a Pinned Library's Own List of Faults

**Date**: 2026-12-25
**Lesson**: A library that Crane ships has a public list of what is wrong with it. It is read when the library is pinned, and again before each release.

**Why**: A fault that stands in such a list is known to everybody but us. Our own tests ask what we thought of, and a campaign of damaged files asks what chance brings; the list is what people found who use the same code for something else.

**What Happened**: An SVG picture of 107 bytes ended the browser (GitHub #1566): a class whose style names the class is read for ever. Crane pins the current source of the library, so there was no newer version to look at, and nobody looked further. Its list had the fault, with such a drawing, since August 11 (memononen/nanosvg#296). So had it four more that touched us: a line of dashes without end (#290), a byte read behind the end of a style (#288, #295), a matrix that is never written (#303) and masks that are drawn as shapes (#304). Three million damaged drawings had not shown the class, for no real drawing has `class:` in a style.

**Fix**:

1. When a library is pinned, read its open issues and pull requests, and its security page, and write down which of them touch us (docs/releasing.md, "What is open against each library", has the addresses).
2. Do so again before each release, from the day of the last look on.
3. "It is the newest version" says nothing. Look at what is open, not at what is released.

**Takeaway**: **The newest version of a library has open faults, and they are written down. Read them before somebody uses them.**
