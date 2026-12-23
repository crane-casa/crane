# Workflow: On a host with two kinds of cores a "native" build has two identities, by chance

**Date**: 2026-12-23
**Lesson**: Where a machine has more than one kind of core, run a whole build on one kind. Zig reads the native processor from the core it happens to run on, in the build runner and in every compile, and its cache takes the answer as an input.

**Why**: The kernel moves processes between the kinds. Two builds of one tree, or two compiles of one build, then name two processors, and nothing one made is found by the other. It looks like a cache that never gets warm.

**What Happened**: spark-1 has ten Cortex-X925 and ten Cortex-A725 cores. Of 40 starts of the compiler 23 said A725 and 17 X925. A job that compiled the HTML test program and then asked for it again compiled it twice, 23 minutes and 20 GB each, and ten lanes waited for memory on that host. The two command lines were the same but for the cache's directories, and even the build runner had been made twice: that was the sign.

**Fix**: The pool's Zig shim starts a build with `taskset` on the faster kind (tmp/remote/zig-shim.sh `one_kind`, with its self-test). Forty starts of forty then say the same.

**Takeaway**: **When a build compiles again what it has just made, compare the two command lines with the directories taken out. If nothing is left, ask the compiler what machine it thinks it is on.**
