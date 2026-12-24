# Workflow: Put each build where its compiler is fast

**Date**: 2026-12-23
**Status** (2026-12-24, lane nightly1): true for a program with debug information. Without it (`-Dstrip-tests`, which the pool's `zig` gives a whole run of the tests on those hosts) the same program takes 141 seconds and 12 GB on arm64 Linux and 110 seconds and 8 GB on a Mac, so a lane's test job goes there when x86-64 Linux has no room; a run of one file (`-Dtest-file`) and a plain debug console stay on x86-64 Linux ([what the debug information costs](workflow-ask-of-every-compile-who-reads-its-debug-information.md)).
**Lesson**: The same test program costs seventeen times the time and four times the memory where the compiler has no fast back end for that processor. A host that looks free is not the right host until the build's price there is known.

**Why**: Zig's own back end makes debug programs for x86-64 Linux. On arm64 Linux and on macOS a debug program goes through LLVM, as a release program does everywhere. A free arm64 host therefore takes release programs at the usual price and debug programs at the worst one.

**What Happened**: One x86-64 host was in a measurement for two hours, the other was full, and an arm64 Linux host stood free. Seven lanes sent their plain debug tests there: ten builds of 18 to 24 GB each, 15 to 22 minutes long (77 seconds and 6 GB on x86-64). Eight more filled both Macs. The release programs, which that host makes as well as any, waited 40 minutes for memory on the full x86-64 host, because the hand-over asks for a host on which nothing waits. After the lanes moved, the arm64 host went from ten builds to one within three minutes and took four release programs at once.

**Fix**:
1. `crane-remote.sh` refuses a lane's plain debug build on macOS and arm64 Linux, and says where it is fast (`pool_slow_debug` in tmp/remote/pool-lib.sh).
2. The whole macOS run and the thread-checked runs are the batch's, once for all its members.
3. The hosts' build ledgers hold the learned time and memory of every program (`crane-ledger.sh status`, `need=` and `dur=`): compare two hosts' lines for the same program before sending a kind of work to a new host.

**Takeaway**: **Ask what a build costs on a host before asking whether the host is free.**
