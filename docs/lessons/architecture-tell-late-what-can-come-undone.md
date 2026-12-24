# Architecture: Tell late what can come undone

**Date**: 2026-12-24
**Lesson**: A change that can be taken back before anybody looks is not worth a report when it is made. Note where it began, and compare when somebody asks.

**Why**: A cache that is told of a change can only be made stale: a mark says that something may be another, and nothing takes it off but a reader who does the work and finds that nothing was. Whoever asks "is there something for me?" without doing that work has to answer yes.

**What Happened**: The layout hears of each element that comes to `:hover` or `:active` since GitHub #1053. A click presses an element and lets it go. Both marked it, the marks said that the focused element's style may be another, and every click on a button got an update of the page to find out that it was not (GitHub #1090). In Long Animation Frames the key that came after the click belonged to the click's frame, in half of the runs of a test. Before, a style knew by its key what was designated when it was made, and a press with its release came out as the same key: the comparison had been there, and the mark was put beside it.

**Fix**: The states mark no style, for the keys answer for them. The layout, which has no keys, is told when it is asked for: what was designated when it heard last is kept beside the elements that were reached since, and where the two are the same nothing is said (`dom/style/designations.zig`, `Unheard`). Animations were told in that way already.

**Takeaway**: **Before you mark at a change, ask whether the change can be undone before the next reader. If it can, keep the state from before it and compare at the question.**
