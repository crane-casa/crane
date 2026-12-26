# Testing: A block of referrer-policy files with NetworkError on a Mac is the Mac's ports

**Date**: 2026-12-25
**Lesson**: A fast sweep of the whole worklist can use up a Mac's outgoing ports. The files that run just then end with "Page load error: error.NetworkError" on whichever side is running. It is no finding of either build.

**Why**: macOS gives outgoing connections the ports 49152 to 65535, 16,384 of them, and keeps each for 30 seconds after its connection has closed. The web tests' server closes most connections after one answer, so each request costs a port. Linux has 28,232 (32768 to 60999) and takes a closed one again at once on the loopback.

**What Happened**: The Mac runners of two builds were compared over the whole worklist (GitHub #1394). The second side lost 477 subtests in 80 files, 78 of them in referrer-policy/. It looked like a fault of the second build. The server's log had "OSError: [Errno 49] Can't assign requested address" 20 times, all in the minute in which those files ran. The 1,478 files of referrer-policy/ alone held 13,676 ports with 15 runners; in the whole list other directories come just before. Each of three re-runs gave the second side every one of them back.

**Fix**:

1. Look for the sign: a block of neighbouring files, most in referrer-policy/, that say NetworkError or "Failed to fetch". `grep "Errno 49" ~/wpt-serve.log` on that Mac says whether it was the ports.
2. The comparison's own re-runs clear such files (`LOST-AGAIN 0/3` means that none of three re-runs lost it).
3. Fewer runners do not help: the server sets the pace, and 11 runners took as long as 15. A longer listen queue does not help either: no connection waits, there is no port to make one from.
4. More ports do (`net.inet.ip.portrange.first`), which is a setting of the machine and its owner's to change.

**Takeaway**: **Before a block of network errors counts against a build, ask the machine whether it had a port left.**
