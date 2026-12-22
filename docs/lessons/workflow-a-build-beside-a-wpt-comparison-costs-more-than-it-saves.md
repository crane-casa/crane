# Workflow: A build beside a WPT comparison costs more than it saves

**Date**: 2026-12-22
**Lesson**: Start no build on a host from a comparison's START to the end of its bug-finding run.

**Why**: The comparison's 32 runner processes fill a 32-thread host. Each test has 10 seconds of wall time, so a host that is short of memory for three minutes turns every test that runs in those minutes into a timeout.

**What Happened**: While a merge train's comparison ran, the next train's unit tests and browser tests were started on the same host beside seven lane builds, to use "idle" threads. From 9:35:40 to 9:38:40 AM ET the runners did 40 to 130 files in twenty seconds in place of 1,000 (load 57, two link-time optimizations of 10 GB each, memory stalls). 171 files lost 580 subtests, all of them in that slice. Every one passed three re-runs. Telling chance from a bug then took an hour: the report could not be read, and two kinds of finding had no rule (GitHub #809, #810).

**Fix**:

1. Let waiting builds in before the comparison starts, never while it runs.
2. Place the losses in time before you read one of them: add up each shard's `wall_ms` and see in which twenty seconds the timeouts lie. One slice means the host, not the change.
3. Then compare each lost file with its three re-runs.

**Takeaway**: **Losses that share a time slice have one cause outside the tree. Plot them by time first.**
