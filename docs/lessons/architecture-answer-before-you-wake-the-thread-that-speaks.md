# Architecture: Answer before you wake the thread that speaks

**Date**: 2026-12-25
**Lesson**: Where a command is answered on one thread and makes another thread speak, send the answer first and post to the other thread after it. The order that a client sees is the order of the sends, and nothing else makes one.

**Why**: The two orders look the same in every test on a quiet machine: the thread that answers has a few instructions to go, the other has to wake up. On a busy one it is woken already, or the first loses its processor in between, and once in a hundred times the client hears of a thing before the answer that names it. A client that keeps what it hears by its name drops what has none, and waits for it for ever.

**What Happened**: `Target.attachToTarget` posted the attach to the worker's thread and then returned the session's id. A worker that has started says `Inspector.workerScriptLoaded` as soon as a session attaches. Puppeteer makes its object for the session when it has the id, and waits for that event before its first call on the worker. Its own suite failed one test in one run, alone it passed; a loop of 300 attaches in 16 programs failed in 15 of them.

**Fix**:
1. The command announces the session, answers, and only then tells the other thread.
2. The test asks for fifty at once, twenty times, and looks at the order of the messages alone: the other thread is awake then, and there is no time in it.

**Takeaway**: **For each command whose answer names something that another thread will speak about, find the line that posts to that thread: it stands after the answer. Prove an order by many at once, not by one at a time.**
