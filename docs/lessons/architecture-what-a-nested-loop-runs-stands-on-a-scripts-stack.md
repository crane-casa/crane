# Architecture: What a nested loop runs stands on a script's stack, so what it ends is told now and ended later

**Date**: 2026-12-26
**Lesson**: A message that runs in the debugger's pause, or while a `window.open()` waits, runs below a page's script. Where it ends a page, everybody may hear so at once, but the page's realm goes at the next task boundary.

**Why**: Tasks never run below a script, and so "queue a task" is enough for a page that removes its own frame or closes itself. A DevTools session's messages are no tasks: the nested loop of a pause runs them on the stack of the script that stands there. A close that is right at a task boundary frees what the script returns into.

**What Happened**: Random valid commands found two ends of the browser that no test had. A tab was closed by `Page.close` while it stood at a breakpoint in a timer's callback: the callback returned into a realm that had ended (GitHub #1842). And a session disposed of the browser context that it was in: what the session left was let go of through the context's Browser, which the same command had freed (GitHub #1840). There was a test of a page that is closed at a breakpoint, and it passed: its breakpoint stood in the client's own `Runtime.evaluate`, below which there is no callback to clean up.

**Fix**:
1. Ask whether a script stands below, at the one place that ends the thing (`Browser.closeTab`, `belowScript`), and not in each command that calls it. The engine knows it: `engine.hasRunningScript`.
2. Ask the page (beforeunload) and tell the host at once. A client that waits for the tab to go must not wait for another tab's breakpoint.
3. End it in an urgent task of the loop.
4. What a command still needs after its answer is taken off the thing that the command ends before that ends (`Server.uninstallSide`).
5. Test every place where a script can stand against everything that ends a page. A table of 440 ways found one that was wrong, and that no other was.

**Takeaway**: **Before a session's command ends a page, a frame or a Browser, ask what stands on its stack: tell the end now, and make it where no script stands.**
