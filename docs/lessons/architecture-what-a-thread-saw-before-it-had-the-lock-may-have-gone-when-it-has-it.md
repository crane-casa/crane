# Architecture: What a thread saw before it had the lock may have gone when it has it

**Date**: 2026-12-26
**Lesson**: A thread that decides on work without the lock and does it under the lock may do it after the owner has ended; the work itself must know what it needs, and do nothing without it.

**Why**: "Is there something to read, and does anybody want it?" is asked without the lock, because a thread that takes a lock to ask is in everybody's way. Whoever holds the lock meanwhile may be the last client, going.

**What Happened**: The MCP server's thread (src/devtools/mcp/watcher.zig) saw that a page had said something while a client was there, and waited for the lock. The client's end held it, and let go of the pages: their sessions were gone, and they counted as not set up. Then the thread had its turn, set up "every page that is not set up", and sent `Page.enable` and three more to a session with no name. The pages counted as set up from then on, and the next client's sessions were never told to tell anything. One of 200 reloads on a crowded host never ended (GitHub #1809), and by the same way a page's console and its requests were empty lists, which no test had noticed, since an empty list is an answer.

**Fix**: The step that sets a page up does nothing for a page without a session, and it runs again when the page has one. A test takes the thread's late turn itself, under the lock, between two clients, and asks for each thing that the setup is for.

**Takeaway**: **Look at each "not done yet" flag that an end sets back, and ask who may set it again before the next beginning.** Put the condition into the step, not into its callers: the thread was the one caller that nobody had thought of. When a test hangs once in hundreds of runs, run it with the new thread switched off beside it; that answers in minutes whose fault it is.
