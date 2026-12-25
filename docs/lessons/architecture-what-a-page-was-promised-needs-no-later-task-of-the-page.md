# Architecture: What a page was promised needs no later task of the page

**Date**: 2026-12-25
**Lesson**: A page can go away between any two of its tasks. Work that must happen whatever becomes of the page is done, or handed to somebody who outlives it, in the task that promises it; only its events may wait for a later one.

**Why**: The specification says "run these steps in parallel" and "queue a task" beside each other, and an engine without a process for the store runs both as tasks of the page. The second kind may be lost with the page, and the first kind may not. The code looks right, since the next task follows at once in every test that keeps its page.

**What Happened**: An IndexedDB transaction whose last request had succeeded, or whose commit() was called, was only marked as committing; the page's next task executed what was left and wrote it (GitHub #1471). A frame that was removed when it said "stored", a worker that closed itself, a page that saves a draft in `pagehide`: each lost its records, every time, without an error, where Chrome and Firefox keep them. It had been there since the module was written. Two other things of a page that has gone were in the way of others, for the same reason: a request that waited at the head of a database's queue had no task to leave it, so nobody could open the database again, and a page that the back/forward cache keeps held its stores until it was shown again (GitHub #1475).

**Fix**: `TransactionTask.commitAhead` (src/webidl/impls/IDBTransaction.zig) executes and writes in the task that ends the transaction, and leaves the events to their tasks. The end of the page's global, a kept page and a Browser that leaves are told to the server (src/storage/indexeddb/server.zig `endEnvironment`, `keepEnvironment`), which goes through what is theirs.

**Takeaway**: **For each task that code queues, ask what is lost if the page ends before it runs. An event may be lost. A write that was promised, and a place in a queue that others stand in, may not.**
