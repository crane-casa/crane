# Architecture: Who can reach a held page waits with it

**Date**: 2026-12-25
**Lesson**: To hold something back until its owner has set it up, hold what it does by itself and whoever has a reference to it: a popup's navigation, and the script of the page that has just opened it.

**Why**: A client that asks for `waitForDebuggerOnStart` sets a new tab up over another thread, message by message, and lets it go. Crane held the popup's navigation before its fetch, and took that for the whole of it. But `window.open()` gives the opener the popup's window: its next line writes into the document, navigates it, sets a listener, or closes it, before one of the client's scripts, functions or headers is there. And the popup's empty first document had run the client's scripts for new documents already, of which there were none.

**What Happened**: 12 of Playwright's 27 specs of popups and of the pages that a context opens failed (GitHub #1245). A request that a route was to answer went out, and a function that the client had exposed was missing on the opener's next line. Chrome 160 stands still in `window.open()` until the client lets the popup go; asked over DevTools, the opener's own `Runtime.evaluate` has no answer before that.

**Fix**: `window.open()` waits on its caller's stack (`Browser.waitForRelease`), in the nested loop of a debugger's pause, where the sessions' messages alone run. Every end of the wait is a message that the loop serves, for a task posted to the thread runs only after it: the release, the close of either tab, the end of the last session that waits. A window opened with noopener, which `open()` gives nobody, waits by itself. The script that is found below the wait may have lost its window, its document or its popup: each is asked for its generation before the next step.

**Takeaway**: **Before you hold an object back, list who can reach it meanwhile. Each of them waits as well, and each end of that wait has to arrive while they do.**
