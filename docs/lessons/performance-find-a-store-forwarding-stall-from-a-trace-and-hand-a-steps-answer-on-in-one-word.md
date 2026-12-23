# Performance: Find a store-forwarding stall from a trace, and hand a step's answer on in one word

**Date**: 2026-12-22
**Lesson**: On a hot path, whatever one step hands the next must be one word: a pointer, an enum, an integer, a packed struct. An optional struct, a small struct of booleans and pointers, and an error union with a value go through memory where they are made on more than one path. They are read back wider than they were written, and each such read costs about 15 cycles that no instruction count shows. A single-step trace with registers names every one of them exactly.

**Why**: A processor hands a load the bytes of a store that has not reached the cache yet only when ONE store holds all of them. When a load spans two older stores, or is wider than the one store it meets, it waits until they have left the queue. Zig makes such pairs from ordinary code. A value of an optional struct, a struct or an error union has a result location, so an `inline fn` or a labeled block with several exits becomes, in LLVM's IR, a choice between addresses followed by a copy, which LLVM cannot turn into registers. The fields are stored one by one, a flag as one byte, and the copy reads 16 or 4 bytes at once. A struct whose address goes to any function that is not inlined, on any path however rare, stays in memory on all paths too.

**What Happened**: Lane sel667 (GitHub #689) had `matches()` and `closest()` at 0.89 to 1.16 times Chrome's instructions and 1.04 to 1.40 times its cycles. The counter `ls_bad_status2.stli_other` said 5 to 13 a call, against Chrome's 0.1 to 7, but not where, and a cycles profile smears them over the instructions behind. The trace named four pairs in every call:

| What was handed on | The load and its store | What replaced it |
|---|---|---|
| `?CallText`, a slice and a pointer in an optional: the String argument's text | 16 bytes over 8 | `?*CallText`: the address of the kept text, whose bytes lie right behind it |
| `QueryContext { html_document: bool, quirks: bool, caches: ?*QueryCaches }`, returned by value | 16 bytes over 1 | `packed struct(u64)`: the address with the two booleans in its low bits |
| `Error!bool` from the matcher | 4 bytes over 1 | `enum(u8) { no, yes, ask }`; for a node, `enum(usize) { none, ask, _ }` |
| `error{AskGeneric}!bool` from the member | 4 bytes over 1 | the same enum, and `return error.AskGeneric` as a statement of its own |

Two more were in the paths behind them: `?ValueId`, now a `ValueId` with a reserved `.none`; and the call's context struct, passed by address to a function that is rarely called, now its four words as arguments. A call of `matches('*')` went from 150 cycles to 81 while its instructions went from 496 to 430; Chrome's takes 97 and 574. With the rest of their batch the six rows are at 0.72 to 0.89 times Chrome's cycles.

**Fix**:
1. Read cycles from the RUNNING loop, not from two whole runs: attach `perf stat -e instructions:u,cycles:u,ls_bad_status2.stli_other:u` to the page's process for a second, several times, and scale by the instructions an operation has. On a busy host the windows agree within 2 to 5%, and no start-up is in them. The counter moves by two for each failure.
2. To find the pairs, single-step the page's thread for some twenty operations (`PTRACE_SINGLESTEP`, `PTRACE_GETREGS`), work out each load's and store's address and size from the disassembly and the registers, and look back from each load to the youngest store that overlaps it. Report it when that store does not hold all the load's bytes. A trace is exact and does not care what else the host does. Then ask `llvm-addr2line -i` for both source lines. The integrator keeps the scripts (`fwd.sh`, `fwd.py`, `stepr.py`).
3. Replace the value by one word, as in the table. Where that is not possible, pass the words as separate arguments, or make the caller test the precondition and return the plain struct.
4. Pin the shape with a test at compile time: `tests/dom/sel667_one_word_test.zig` asks each direct member's text type and each matcher's answer type whether it is one word.
5. Do not reorder or merge fields to please one load: the next compiler version chooses other widths. One word is right for every width.

**Takeaway**: **When cycles are high and instructions are not, trace the loads that wait for their own stores; the cure is nearly always a one-word answer where a struct, an optional or an error union was handed from step to step.**
