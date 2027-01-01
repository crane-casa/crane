# Testing: A program's peak on Linux depends on how its file came into the page cache

**Date**: 2026-12-31
**Lesson**: The resident memory of one and the same program differs by 15 MB on Linux, by what read or wrote its file last. Copy every program anew, side by side, before a comparison.

**Why**: `ru_maxrss`, `VmHWM` and `VmRSS` count the pages of the program's file that are mapped, and a fault maps more than the page that was touched. It maps what lies around it in the page cache, as far as that is there and in the pieces in which it was put there. Those pieces are small after a copy and large after a file was read from its beginning to its end: a fault mapped 65 KB of code on average in a program that had just been written, and 131 KB in one that had come back from the disk. That the pieces are the large folios of the page cache fits what was seen; it was not shown.

**What Happened**: Two builds of the release were compared by the peak of one small page (`--dump-dom`, 528 bytes with a script, x86-64 Linux 7.0, ext4). One read 30.5 MB, the other 23.1. The first file was a day old and had come back from the disk, the second had just been written. Both copied anew: 24.2 and 23.1. The rest of the difference was real. The same program, the same page, seven runs each:

| The program's file was | peak | page faults |
|---|---|---|
| read back from the disk by running it | 20.5 MB | 1,435 |
| on a file system in memory | 22.8 MB | 1,436 |
| written by `cp` | 23.1 MB | 1,433 |
| read back in blocks of 4 KB | 28.3 MB | 1,340 |
| read back by `cat` | 36.0 MB | 1,283 |

Another build of it read 23.5 MB when `tar` had unpacked it, 30.2 when a program had unpacked it in blocks of 16 KB, and 40.2 when `sha256sum` had read it back from the disk.

The process's own memory (`RssAnon`) was 3.8 MB in both of the programs that were compared. The machine does not lose the rest: the pages are in its cache whether a process has them mapped or not.

**Fix**: `cp` each program to a new file on the same file system, one after the other, right before the comparison, and run them in turn. Give `RssAnon` beside the peak: it does not move. A profile, a checksum or a `strip` that reads the file changes the peak of the next run.

**Takeaway**: **A peak with file pages in it compares two files as well as two programs. Bring both files into the page cache in the same way first.**
