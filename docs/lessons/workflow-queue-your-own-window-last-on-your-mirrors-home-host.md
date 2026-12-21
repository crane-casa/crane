# Workflow: Queue your own window last on your mirror's home host

**Date**: 2026-12-20
**Lesson**: A window you queue on the host where your mirror lives closes that host to your own later work as well: your crane-remote jobs wait, and `crane-pool.sh copy` refuses to read a frozen console out of it. Queue the window after the other jobs that need that host, or move those jobs elsewhere first.

**Why**: The window queue drains its host before a window runs: the host takes no new job while it waits for running builds and the load gate, and then stays closed for the window's whole length. The drain does not exempt the window's owner. A crane-remote job of the owner's mirror does not move to the other Linux host while its home is closed: it prints "no room for <mirror> yet" and waits. `crane-pool.sh copy <mirror> <dir> <other host>` refuses because the source host is closed for a timed window. A queued `job` (a Linux instruction cost job) waits behind the window too.

**What Happened**: Lane nl687 froze its A/B runners and its Linux cost console in w6-l on linux-1, then queued the full A/B there first. linux-1 drained for 23 minutes behind another lane's build and ran the A/B for 22 minutes. In that time:
- the copy of the cost console to linux-2, which would have let the cost job run in parallel, was refused;
- the Linux verify and the census, both crane-remote jobs in w6-l, sat at "no room";
- the cost job queued behind the window.
Later another lane's A/B on linux-1 held the lane's attributes-only cost job and its seed replays for 40 minutes. A Mac M,C window on macos-2, w6-m's home, did the same to the macOS verify ("moving w6-m would copy it on macos-2.local inside that window - not running") and kept the release smoke off that host for the window's length.

**Fix**:
1. Before queueing an A/B or cost window, list what else the lane still has to run on the same mirror: verify, census, replays, a cost job.
2. Start those first, or copy their inputs to the other host first (`crane-pool.sh copy` works only while the source host is open).
3. Queue the window last. For a smoke during your own Mac window, use an extra mirror pinned to another Mac (`crane-pool.sh pin <lane>-m macos-1.local`), and delete it at cleanup.

**Takeaway**: **Your own window closes your own mirror's host: do every other job that needs that host, and every copy out of it, before you queue the window.**

