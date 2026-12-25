# Architecture: An end that is told in parts is another event

**Date**: 2026-12-25
**Lesson**: When a thing goes with all that belongs to it, a listener that is told of each part's end takes them for something else. Say from the outside that it goes, and be silent about the parts.

**Why**: A client knows the parts of a page by what usually ends them. Execution contexts end at a navigation, a request ends by failing, a command in a page ends with an error when its context is lost. Each of these is true as a page is closed, and together they are the story of a navigation in a page that goes on.

**What Happened**: A page that was closed told its clients of every request that was given up, of its contexts' end and of an error for each command that waited in them, in an order that the threads happened to run in; its session's end came last (GitHub #1346). Playwright's `page.evaluate()` failed with "Execution context was destroyed, most likely because of a navigation" where the page had been closed, and an MCP tool waited out its whole limit, since nothing said that nobody was left to answer it.

**Fix**: The closing itself is told where it begins and where its documents have been left (`unloading`, `unloaded` in src/html/navigation/observer.zig): between the two a client hears what the page's own listeners do, and nothing of what goes with the page; after them its session ends, and what waited on the session ends with it. Chrome's order, asked for each event (wpt-results/lanes/cmds1/evidence/ends/).

**Takeaway**: **Before an end is told, ask what else ends in the same way: tell the whole thing's end first, and leave out the parts' ends that would mean something of their own.**
