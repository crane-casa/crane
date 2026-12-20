# Performance: A read that allocates less can raise a settled-memory row

**Date**: 2026-12-19
**Lesson**: Taking an allocation off a hot path (here V8's flattening of a cons-string argument) changes when the collector runs. A row read at a settled mark can then hold the workload's garbage when it used to be collected: settled memory rises while the collected figure stays the same.

**Why**: V8 starts collections from allocation. A path that used to allocate on every call (String::WriteUtf8 flattens a cons string first, a fresh SeqString each time) moved the young generation along. Without it, the collection that freed a workload's garbage before perf_bench's `settled` mark comes later or not at all. The `collected` figure (after a forced full GC) doesn't move. That tells "the collector's schedule moved" apart from "something is retained".

**What Happened**: Lane gebn1 (GitHub #551, #595) read one-byte String arguments with String::WriteOneByte, whose WriteToFlat reads a cons tree without flattening it. perf_bench's query.qsa-generated rows build every selector by concatenation, so every selector is a cons string. Their settled footprint rose on both OSes:
- Linux large: 97-100 MB in 9 of 9 launches, against 38.5 MB in 4 of 9 before. The row was already bimodal at the base.
- Linux small: 15.4-17.2 MB against 12.3 MB.
- Mac small: 1.13x steady.
Linux collected stayed within noise. A console-by-console bisect of footprint_settled named the commit, and V8's source named the difference: src/objects/string.cc String::WriteUtf8 calls Flatten, and api.cc WriteHelperV2 does not. Reading through String::ValueView, which flattens a cons string as WriteUtf8 did (Blink's read too) and reads a flat string in place, put both rows back at the base's levels (settled 12.3 and 38.5 MB in 5 of 5) for 25-50 instructions a call.

**Fix**:
1. For a memory row over the bar, read `footprint_settled` and `footprint_collected` per launch (`perf_bench run --collected`; `tmp/gebn1/memrun.sh`), on the commit before and after. Settled up with collected flat means the collector's schedule moved, not retention.
2. Bisect over the batch's frozen consoles, then find what the changed call stopped (or started) allocating, from the engine's source.
3. Keep the allocation behaviour the base had where the engine's API offers it (String::ValueView), and pin it with a heap-growth test that does not depend on settle timing (V8 used_heap_size before and after 200 reads, with a full collection first).

**Takeaway**: **A "cheaper" engine call that allocates less can still fail a memory row: it moves the collection. Check settled against collected before calling it retention, and match the engine's own read (here ValueView's flattening) rather than skipping work the collector's schedule relied on.**
