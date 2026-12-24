# Workflow: A closed host takes no job of a mirror that lives there

**Date**: 2026-12-23
**Lesson**: A shared run on a host that is closed for a comparison never starts, and says so only in its own log: read the first line of every log a minute after the start.

**Why**: A build mirror has a home. When its home is closed, the pool refuses the job, whatever host the command names. The caller waits in the background and its output is a file that nobody reads until the run is wanted.

**What Happened**: Three runs of batch 15 (the plain verify, the browser tests, the cross links) were started at 9:48 AM ET on mirrors whose home was the host that had been closed for the comparison an hour before. All three were refused at once. It was seen at 11:05, when the gate asked for them, and they ran again at the next tree: no time was lost only because that tree changed anyway.

**Fix**:
1. After a set of starts: `for f in <evidence>/*.log; do tail -1 "$f"; done`, once, a minute later. A log that ends in "refused" or "closed" is no run.
2. The integrator's own jobs on a host that it closed itself name the window they belong to (`CRANE_BUILD_IN_MY_WINDOW`).
3. The watcher of a batch (`tmp/train/b/watch.sh`) prints the logs that ended; what is missing from its list after the expected time has not begun.

**Takeaway**: **A run is started when its log says on which host and with which job, not when the command came back.**
