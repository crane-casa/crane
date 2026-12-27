# Workflow: A pattern made from an empty name matches every process

**Date**: 2026-12-26
**Lesson**: `pgrep -f "^$T"` with nothing in `T` is `pgrep -f "^"`: every process of the account. What ends a process takes a number that was read, never what a search has just found.

**Why**: A shell variable with nothing in it is no error. It leaves the word that it stands in, and a pattern without its name is not a narrower pattern but the widest that there is. The name is empty just when something else has gone wrong already: the file is not there, the host did not answer, the build's folder was deleted. `kill` says nothing about what it ended.

**What Happened**: A lane wanted to know which threads one test left behind, and wrote a small script for a build host that all lanes share: find the test's program in the build's cache (`T=$(ls -t .../o/*/tests-devtools | head -1)`), start it, look at its threads, and end what is left over, `for p in $(pgrep -f "^$T"); do kill $p; done`. A build's cache is deleted when its job ends. So `ls` found nothing, `T` was empty, and the last line, which was there to tidy up, ended every process of the account on that host: what keeps the host's jobs in order, the server of the web tests, and about ten jobs of eight lanes, one of them the build of a security repair that had to land that night.

The rule was there twice, in the lane's brief ("exact pids, after you read the command line") and in [the lesson about a job whose pid leaves its script running](workflow-killing-a-pool-jobs-pid-leaves-its-script-running.md), whose status line tells of a pattern that went straight into `kill` a month before, with luck. A look through the lane's other scripts found the shape four more times: one that looked groups up by a mirror's name and ended them on the same line, and three that ended each Safari that had not been on a list.

**Fix**:

1. What a script started is ended by the pid that it got then: `program & p=$!; trap 'kill "$p"' EXIT`.
2. What it did not start is ended in two steps. The first prints (`ps -o pid=,pgid=,args= -p ...`), a person reads the command line, and the second has the numbers written in it: exact pids, or a process group whose leader's command line was read.
3. `set -u` in each script, and `${name:?what it is}` wherever a name says what is ended or deleted. The script then stops where the name is missing.
4. A script asks whether it found the thing before it does anything with it: `[ -x "$T" ] || exit 1`.
5. When it has happened, say so at once and with the whole list of what ended, before you look for the reason. The others can start again in minutes what they know to be gone.

**Takeaway**: **Never search and end in one step: with an empty name the search finds everything. Exact pids that somebody has read, `set -u`, and `${name:?}`.**
