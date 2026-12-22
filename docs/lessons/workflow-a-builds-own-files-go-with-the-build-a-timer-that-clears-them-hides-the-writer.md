# Workflow: A build's own files go with the build; a timer that clears them hides the writer

**Date**: 2026-12-22
**Lesson**: When a disk is slow because builds fill it, change what the builds write and who deletes it. A job that trims or sweeps by the clock treats the symptom, and costs the builds beside it more than it gives back.

**Why**: A consumer SSD that is nearly full writes at a tenth of its speed, and one that was never told which blocks are free behaves as if it were full. One `zig build test` writes 23 GB, almost all of it test executables that run once and are never read again; two thirds of each is debug information that a passing test does not use. With eight builds side by side the compilers waited for the disk (`balance_dirty_pages`) and not for the processors: tests/html took 16 minutes to compile, and 42 seconds with its cache in memory.

**What Happened**: The Linux hosts slowed down from day to day. The first repairs were timers: an hourly `fstrim`, then a daily one, then one that waited for an idle host. Each took up to an hour and a half and slowed every build that ran beside it. The user asked why the builds did not clean up after themselves. They could:

- 1.3 TB of the two disks were build caches nobody would read again. Deleted once, 88 per cent full became 43, and 62 became 36.
- A build's cache lives in memory where there is room for it (a tmpfs, with a bound that leaves the compilers theirs), and is deleted when the job ends.
- The disk is mounted with `discard`, so a deleted file's blocks are given back when it is deleted. No timer is left.
- `-Dstrip-tests` builds a whole run's test executables without debug information: a third of the size, 40 per cent less memory to compile (GitHub #817).

The whole Linux test run went from 98 minutes to 14.

**Fix**: Ask three questions of every file a job makes: does anyone read it after the job, does it have to be on the disk, and does it have to be that large? Then let the job that wrote it delete it, in its own exit path, a killed job included.

**Takeaway**: **A sweep that has to run again tomorrow is a sign that the writer does not clean up. Repair the writer.**
