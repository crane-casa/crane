# Testing: Try every way that a page has, not the one you changed

**Date**: 2026-12-23
**Lesson**: A change of what keeps a node alive is tested by a table of every operation that can take the node away, each on a page that must end with nothing alive. It finds faults in operations that nobody changed.

**Why**: A test for a change goes through the paths that its author had in mind. A list of operations is written from the outside, from the standard's members, and costs one line each. The check at the end of the page is the browser's own ("N node(s) alive at the agent's end"), so no test has to know what may leak.

**What Happened**: Static node lists stopped holding each of their nodes (GitHub #934), and the test for that takes a node out of its tree in 41 ways, in nine places: `remove()`, `innerHTML`, `moveBefore()`, `adoptNode()`, a range's four operations, `document.open()`. The lists were right in all of them. `range.surroundContents()` was not: it made a DocumentFragment for itself and kept it, and with it the page's whole document, until the browser ended (GitHub #972). The ranges' own tests asked for the resulting tree, and the web platform tests cannot see memory.

**Fix**:
1. Write the operations down as strings of script, one a line, and run each at each place.
2. End the page after them, and let the end's own check speak. Name the way in the message (`errdefer`), and to find the culprit run each way on a page of its own.
3. When one leaks, look at every other step of the same shape: fifteen steps make a fragment for themselves, and an exception in two of them left more behind.

**Takeaway**: **Write the table of every operation that can touch what you changed, and let the page's end say what stays: it tests its neighbours for nothing.**
