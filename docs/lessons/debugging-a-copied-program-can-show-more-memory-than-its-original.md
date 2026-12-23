# Debugging: A copied program can show more memory than its original

**Date**: 2026-12-23
**Lesson**: The resident size of a program counts the pages of its own file that the kernel has mapped, and how many it maps depends on how the file lies in the page cache. Two copies of one program differ.

**Why**: Linux keeps the cache of a file in folios of up to some megabytes and maps a whole one at the first touch. How large they are depends on how the file was written and read (a copy over ssh, a build's link, a read ahead), not on the program. `VmRSS` and `ru_maxrss` count each mapped page.

**What Happened**: The release program of a branch, copied to the measuring host, took 50.5 MB for an empty page where main's took 32. All of the difference was `RssFile` (43.2 MB for 26.8); `RssAnon` was the same to the kilobyte. Dropping the file from the page cache changed nothing. A fresh copy of main's program took 39.2 MB, one of the branch's 39.5, and from `/dev/shm` they took 35.1 and 35.0: there was no difference.

**Fix**:
1. Before you look for a cause in the code, read `RssAnon`, `RssFile` and `RssShmem` of both programs in `/proc/<pid>/status`.
2. Is the difference in `RssFile`, and the same in every row? Copy both programs to `/dev/shm` and measure them there.
3. Compare the anonymous memory, or programs that came to the host by the same way.

**Takeaway**: **A memory row that is up by the same amount on every page is about the file, not the program. Read the anonymous part, or run both from memory, before you suspect a change.**
