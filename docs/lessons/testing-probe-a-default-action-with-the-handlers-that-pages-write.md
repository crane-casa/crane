# Testing: Probe a default action with the handlers that pages write

**Date**: 2026-12-24
**Lesson**: What a browser does by itself after an event is seen whole only beside the handlers that real pages put there; ask for those pages too, not for the bare element alone.

**Why**: The default action runs between the page's listeners, so its place among them, and what it does when a listener was there first, are part of it. A bare element has no listener to show either.

**What Happened**: Two probes of a press in a bare field agreed: the caret goes to the letter at the mousedown. That was built and its rows were green on paper (GitHub #1132). A third probe asked for the lines that pages have written for twenty years, `onfocus="this.select()"`, the same with a cancelled mouseup, and `onclick="this.select()"`. It showed that the press must leave what the page selects while the field gets the focus, that a press inside of what is selected waits for the release, and that the two browsers differ in whether the caret or the click's listener has the last word. The bare version would have broken "click to select all" on every such page.

**Fix**: For each default action list the idioms that pages use around it (what they cancel, what they set in the handler, what they do again on the second event) and ask each browser for each of them before the design. Keep the answers as rows of the test.

**Takeaway**: **A default action is a step between two listeners: probe it with the listeners in place.**
