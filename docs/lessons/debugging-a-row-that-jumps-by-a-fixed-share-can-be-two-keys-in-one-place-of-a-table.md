# Debugging: A row that jumps by a fixed share can be two keys in one place of a table

**Date**: 2026-12-28
**Lesson**: When two builds differ in one row by the same share in every launch, and the function that has more to do is not ours, look for a table in it that is indexed by an address: which of its keys share a place depends on everything that was allocated before them.

**Why**: V8's `JSON.stringify` keeps the names that it wrote lately in a table of 64 places, by six bits of the name's address (`SimplePropertyKeyCache`, src/json/json-stringifier.cc in V8 16.0). Two names of one record in one place push each other out at every record, and both are written letter by letter. Ten names have such a pair in a third to a half of all layouts. The layout is the same in every launch of a build, so seven launches of each side agree to a hundredth of a percent, and the row looks as certain as a row can.

**What Happened**: `json.stringify` read 1.049 in instructions for a change of the build that has nothing to do with JSON (GitHub #2058), the third time that it cost somebody an hour. No other row of 404 moved. A second read at the full launch count said 1.049 again, as it had to.

**Fix**:
1. Profile both builds by the place in the function, not by the function: `perf record -e instructions:u -c 100003`, then `perf script -F ip,sym,symoff` and a count for each 32 bytes. One loop of `SerializeString` had three times the samples, and `memcpy` fewer: the same strings, written in another way.
2. Read that function for what it keeps between calls, and by what it finds it.
3. Move the addresses and nothing else: the page made an object with 0, 1, 2 ... 64 names of its own before the records. Both builds showed both levels, and the same lower one.
4. Mend the row: records of 250 kinds, so that some have a pair in every build (tests/perf/workloads/json-records.html).

Garbage in front of the records did not move the level: it moves where the collections fall (`debugging-a-smaller-v8-heap-moves-v8s-collections-check-gc-placement-first.md`), and names are not garbage.

**Takeaway**: **Launches that agree to a hundredth of a percent say that a row repeats, not that it measures the change: put something harmless in front of the data, and see whether each build has both levels.**
