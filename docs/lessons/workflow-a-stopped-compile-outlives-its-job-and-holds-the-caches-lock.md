# Workflow: A stopped compile outlives its job and holds the cache's lock

**Date**: 2026-12-23
**Lesson**: When a job is ended, look for the compiles that the memory shim had stopped: a signal waits with a stopped process, and the lock it holds does not.

**Why**: The pool's memory ledger stops a compile (SIGSTOP) while there is no room for it. SIGTERM to a stopped process is delivered when it is continued, which nobody does any more once its job is gone. Its parent dies, it belongs to process 1, and it keeps the lock of the cache folder it was compiling into.

**What Happened**: A job of one mirror was ended by the exact pids of its process tree. One C++ compile in it was stopped. An hour later the mirror's next job came to the same archive, waited for the lock in `locks_lock_inode_wait`, and stood there for 42 minutes with no CPU and no message. It looked like a busy host.

**Fix**:
1. End a job with SIGTERM and then SIGKILL, which a stopped process obeys, and look again until nothing is left: the shell's next command may have begun meanwhile.
2. Look for processes with no parent left that work in the mirror, by their current directory.
3. When a job says nothing for longer than its kind takes, read the wait of its processes before you wait on: `ps -eo pid,ppid,stat,etimes,pcpu,args`, and `/proc/<pid>/wchan`. State `T` with parent 1 is this lesson.

**Takeaway**: **A job is ended when no process works in its folder, and a stopped one answers to SIGKILL alone.**
