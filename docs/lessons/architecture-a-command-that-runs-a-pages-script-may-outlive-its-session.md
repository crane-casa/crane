# Architecture: A command that runs a page's script may outlive its session

**Date**: 2026-12-26
**Lesson**: Whoever calls the page's script comes back to a world in which anything has happened, its own end too. Hold the caller for the length of the call at the one place where every caller passes, not in each of them.

**Why**: A script can stand: at a breakpoint, in a dialog, in `window.open()`. Crane has one thread for a page and its clients' commands, so what stands is a loop on the script's stack that runs the next messages. One of them can be the end of the session whose command called the script. The caller's own frame is still there, below the loop, with its pointers.

**What Happened**: One run of a thousand with random DevTools commands ended the browser. `Page.navigate` had run the page's `beforeunload`, which stood at a breakpoint, and the client had detached meanwhile. The command went on in a session that was freed (GitHub #1867). Runtime's commands had a guard of their own for exactly this, and nobody had asked who else calls a page's script: asked one by one, seven more did, among them each edit of the DOM domain, for a custom element hears of it at once.

**Fix**: src/devtools/page_session.zig `enter` and `leave`:
1. The session's end takes effect at once for its client, and lets the debugger go on. The rest stays as it is until the last command that runs has returned.
2. So no handler has to ask at each step whether its session is still there. A first repair freed each domain at once and left an empty one in its place: the next pointer into what was freed (the contacts of a touch screen) ended the browser at the same table.
3. The same holds for whatever a command has in its hands across the call: the arena of a command is its own while another one runs in its pause, an edit's history keeps what it has let go of until the edit is over, and a list that the script or a client can change is looked at afresh for each next one.
4. The test takes every command that can run a page's script against every way a session can end (tests/devtools/cmds1_session_end_test.zig). A new command of that kind belongs in its table.

**Takeaway**: **If one caller of a page's script needed a guard against its own end, all of them do. Put it where they all pass, and let the test walk through callers times endings.**
