# Workflow: A job crane-remote has placed is cancelled on its host, not by killing the local crane-remote

**Date**: 2026-12-19
**Lesson**: Once crane-remote prints `job pid <N> on <host>`, the job runs on that host whatever happens to the Mac. Cancel it there: stop its exact remote pid and every process under it (the zig build maker, its test launchers, their test executables). Then check that none of them is left. Killing the local crane-remote only stops the Mac's copy of the log.

**Why**: crane-remote detaches the job on the host on purpose ("A dropped connection must not kill the job", tmp/remote/crane-remote.sh): a Wi-Fi handoff once killed a main gate that way. Its header says how to cancel: kill the job's pid on the host. A crane-remote that is still waiting (`no room for <mirror> yet`, `another job for mirror ... is running; waiting`) holds no host work, and killing it locally is enough. A placed one leaves a job behind with no local log to print to. Its builds and tests run beside whatever else holds that host, and its results never reach evidence/.

**What Happened**: Lane lazy635 re-queued its Linux native gate with a corrected verify list. To cancel the first gate it killed the local crane-remote processes. One of them had already been placed on linux-1 (`job pid 3646918 on linux-1`), one minute in. Its bash went, but the zig build maker (3647726) and 38 test processes under it went on running the whole test suite. They ran beside the lane's #635 run on that host, which measures under a CPU floor, and the orphaned job's output had no log to land in. A `ps` on the host showed it. The lane stopped the maker and every descendant by exact pid, checked that none was left, and saw the floor run's own processes untouched.

**Fix**:
1. Before cancelling, read the job's log for its placement line: `crane-remote: job pid <N> on <host>`. No such line: kill the local crane-remote; nothing runs remotely.
2. Placed: on the host, list the job's pid and all its descendants (recursively through `pgrep -P`) and kill exactly those pids. Never a pattern kill: the pool hosts run other lanes' jobs under similar command lines. Check with `kill -0` that none is left, and `kill -9` only the ones that are.
3. Then kill the local crane-remote, and move its log out of evidence/ (superseded/).
4. To avoid needing to cancel at all, queue a job only when its tree and command are final. A crane-remote job copies the worktree when it is placed, so a job queued early runs whatever the tree holds then.

**Takeaway**: **A placed crane-remote job lives on its host: cancel it there, by its exact pid and every descendant, and check none is left. Killing the local crane-remote cancels only a job that has not been placed.**
