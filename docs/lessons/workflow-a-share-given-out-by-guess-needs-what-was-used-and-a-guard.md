# Workflow: A share given out by guess needs a record of what was used, and a guard for when both are wrong

**Date**: 2026-12-23
**Lesson**: Where many jobs share a limit that nobody can exceed, a job's request comes from what jobs like it used, on top of what it holds already, and something watches the limit itself, because the last request will be wrong too.

**Why**: The Linux build hosts keep Zig's caches in memory (`/dev/shm`), and all lanes are one user there, who may fill four fifths of it: 49 GB. A write past that fails with "DiskQuota" in the middle of somebody else's build. Each job asked for room by its command, 8 GB for one directory's tests, and the rule took what the cache held already for a part of that. Zig deletes nothing from a cache, so a cache that held 8 GB asked for nothing, wrote 8 more and was still in order by the books.

**What Happened**: 2026-12-23, 3:11 PM ET. Three caches had filled the share, a fourth build ended with "DiskQuota", and the books showed room.

**Fix** (crane-ramcache.sh):
1. A job's end records its kind (the command without its numbers, hashes and test names), what it began with and what it wrote. The next of the kind asks for the most of the last three and a quarter more, but never less than half of the guess, because a compile that failed wrote little.
2. The request stands on top of what the cache holds, and the books count what each job has written since it began.
3. A guard looks at the share itself every two seconds. Under 6 GB it takes away the caches that nobody uses, then copies finished programs of the jobs that outgrew their request to the disk and puts a link in each one's place with rename(2). Zig never writes a finished output again, reads one through a link and finds it unchanged.

A job that wrote 12 GB where 9 could lie had at most 5.7 of them in memory, with every byte there afterwards.

**Takeaway**: **A better estimate makes the limit rarer, not safe. Give the wrong estimate a slow way out, so that it costs its own job time and never another one its build.**
