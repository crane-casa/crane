# WPT: The stash's take is a get and then a pop, so a poll can delete the value that replaced the one it read

**Date**: 2026-12-21
**Lesson**: wptserve's `Stash.take` reads a key in one round trip and removes it in another. When one request polls a key and another overwrites it, the poll can answer the old value and delete the new one, and the test then waits for a value nobody has. Hold the gap open to prove it; repetition hardly shows it.

**Why**: The stash lives in a process of its own. `take` calls `get`, then `pop`, each through the manager, and handlers run on many threads and processes.

**What Happened**: GH #737. fetch/api/abort/general.any.js timed out about once in 250 runs. Its page polls the handler's state until it reads "closed", and the handler writes "closed" by a take and a put.
- With a 40 ms sleep between take's get and its pop, the test timed out in every run, in a window, a worker and a shared worker. With one atomic pop and the same sleep it passed.
- In 250 runs without the sleep, a log of every take and put showed one lost value, in the one run that timed out.
- Filed upstream as web-platform-tests/wpt#67022.

**Fix**: In a handler of ours, hold `request.server.stash.lock` across the take and the put, in the poll and in the writer (tests/wpt/crane/resources/fetch739-held-body.py).

**Takeaway**: **When a wait fails once in hundreds of runs, look for two steps that should be one, and put a sleep between them: a race you can hold open is proved in one run.**
