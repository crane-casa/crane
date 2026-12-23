# Debugging: A build that uses no CPU waits for a lock, and it may hold that lock itself

**Date**: 2026-12-23
**Lesson**: One program that names a C file in two of its modules, with the same flags, can wait for itself for ever. `/proc/locks` shows it in one look: the same process holds an entry with `READ` and waits for it with `WRITE`.

**Why**: The compiler keeps a shared lock on the cache entry of every C file it compiled until it ends (std/Build/Cache.zig, `want_shared_lock`). An entry that is out of date has to be locked alone (`upgradeToExclusiveLock`). When the file changed while another compile still had the entry, both look-ups of one program wait to have it alone. The first gets it, compiles, and keeps it shared until the process ends. The second waits for that end.

**What Happened**: Two builds of one mirror stood still for 39 and 51 minutes with 0 seconds of CPU, beside jobs that worked. The log said nothing; the time looked like a busy host. The locks named the entry, and the entry's own text named the file: `tsan_guards.c`, which three modules of the network code each compiled. 127 programs of the build named it two to four times (GitHub #899).

**Fix**:
- The file is in one module that the others import, and `zig build check-c-files` fails a program that names one C file twice.
- To see it: `ps -o time=,wchan= -p <pid>` (no CPU, `futex` or `locks_lock_inode_wait`), then the pid's lines in `/proc/locks`, then `ls -l /proc/<pid>/fd` for the entry's name, then the entry's first line for the file.
- To make it happen: a program of three lines, `flock -s <entry> sleep 6` beside it, and a changed file. It says in seconds which conditions it takes. The first explanation, from reading the code, had one of the three wrong.
- To get out: end the build and delete that one entry.

**Takeaway**: **A build job that is late and has used no CPU is not slow. Look at its locks before you wait longer, and make the stand-still happen in a small program before you write down why.**
