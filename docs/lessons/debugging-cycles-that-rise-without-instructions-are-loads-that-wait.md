# Debugging: Cycles that rise without instructions are loads that wait

**Date**: 2026-12-26
**Lesson**: A row whose cycles rise far more than its instructions has a few instructions that wait. Find the hottest single address, read the ten instructions before it, and look for a load of bytes that several smaller stores have just written.

**Why**: The processor serves a load from a store that has not reached memory yet only if one store has all of its bytes. A structure with unused bytes at its end is where that goes wrong: seven bytes are copied as two overlapping stores of four, and read back as two overlapping loads, each of which needs bytes of both stores. Such a load waits until the stores are done, a dozen cycles each time. No line of the source looks like it, no count of instructions shows it, and whether the copy is there at all is the compiler's choice, so it comes and goes from build to build.

**What Happened**: An event that nobody hears, ten levels deep, took 753 cycles where it had taken 584 the day before, with 7 percent more instructions (GitHub #1703). `perf record -e cycles:u` put a third of all its samples on one address: the instruction after a load of the last seven bytes of an optional structure that the path's builder (`src/dom/event_path.zig`) copies for each level. The processor's counter for exactly this said 23 waiting loads a dispatch, against 3 in the build of the day before, and 21 in a build without a profile. So the fast build had been the lucky one.

**Fix**:
1. The hottest addresses: `perf record -e cycles:u -c 1000003`, then `perf script -F ip,sym,symoff` and count the addresses. (Too short a period is throttled and loses samples: the sum must be what `perf stat` says.)
2. The code before them: `objdump -d --start-address=... --stop-address=...`. The address named is the one after the instruction that waited.
3. The proof: `perf stat -e ls_bad_status2.stli_other:u` (AMD; Intel's is `ld_blocks.store_forward`), a call of the row, in both builds.
4. The source line: `llvm-addr2line -i -f -C`, with all that is in line there.
5. The repair: write the fields into their place, or return the pointer and not the optional that holds it, so that there is no copy to choose.

**Takeaway**: **When cycles rise and instructions do not, count what waits. A copy of a structure with unused bytes at its end is the first thing to look for.**
