# Workflow: reserve what a build needs in each phase, not its peak from the first minute

**Date**: 2026-12-22
**Lesson**: A build host whose memory ledger reserves each build's PEAK for its whole life looks full while most of its memory is free. Reserve each phase when it starts, and keep one last phase's room free, or builds that wait for theirs hold the host for ever.

**Why**: Link-time optimization (GitHub #746) gave the Linux release build a second phase: a compile that holds 11.5 to 15 GB for 15 to 25 minutes, then a linker, a child process of its own, that takes 10 to 12 GB more for 8 to 12. The ledger learned the sum, 24.8 GB, and reserved 27.4 GB from the first minute. Four consoles filled a 122 GB host on paper.

**What Happened**: On 22 December six release compiles stood stopped (SIGSTOP, `ps` shows `T`) for up to 33 minutes on a host with 82 GB available. Each lane read its own log, which says "waits for memory", and nobody added up what the host really used. The linker is a root of its own now (`<name>:link` in the ledger's list, `<name>:relc` for the compile), admitted when it starts, before any compile, and the room of ONE link is kept free of other release compiles while no link runs. A Debug compile may take that room, because it ends by itself in minutes; the first version forgot that and held three of 1 to 4 GB beside 49 GB of free memory.

**Two traps in the repair**:
- A phase that waits while it holds the phase before it can deadlock with others like it. Keep the last phase's room free (the banker's rule), serve last phases first, and let one go in on the headroom when the compiles outgrew their sizes.
- Running builds keep the ledger code they started with, each in a tracker process. To renew them, take the ledger's lock (a directory) yourself, end the trackers, then give the lock back: the next pass of any other tracker starts new ones. A tracker ended with SIGKILL while it holds the lock leaves nothing admitted on the host for a minute, and one ended with SIGTERM lets go of every compile it had stopped, all at once.

**How to see it**: `ps -eo pid,stat,etimes,cputimes,rss,args | grep 'zig build-exe'`: a state `T` with an elapsed time of minutes and no CPU time, beside `MemAvailable` in the tens of gigabytes.

**Takeaway**: **When builds wait for memory, compare what is reserved with what is used before adding a machine.** A learned peak is a fact about one moment of a build, not about the build.
