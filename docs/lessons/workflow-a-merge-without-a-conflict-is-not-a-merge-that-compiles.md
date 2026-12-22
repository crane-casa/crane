# Workflow: A merge without a conflict is not a merge that compiles

**Date**: 2026-12-22
**Lesson**: One branch changes a type, the other adds a new reader of the old type. The two never touch the same line, so git merges them in silence and the tree does not build. Compile the merged tree before you name it as a tip.

**Why**: git compares lines, not types. The checks a lane likes to quote after a merge - no conflict, "our own diff is byte-identical to before" - say only that git kept both sides' text. They are true of a tree that cannot compile.

**What Happened**: GH #751 added `retireByteStream` to `src/dom/streams_readable.zig`, which asked `c.queue.items.len`. Meanwhile another lane made a stream's queue a `Fifo` (#652): `items` became a function and the length `len()`. The merge of the two had no conflict and #751's own diff was unchanged to the byte, so 497a8de30 was sent to the integrator as a train's tip with nothing run at it. ready-lints said `no field named 'items'` about ten minutes later; one expression repaired it. A train staged in those minutes would have failed its first gate, for every lane in it.

**Fix**:
1. After a merge, build before you report. `ready-lints.sh` compiles every module; the smallest test filter that reaches your files does too.
2. Until it has built, call the merged commit a merge, not a tip.
3. For the types your new code reads, look at what the other side did to them: `git diff <old base> <new base> -- <files your code imports>`.

**Takeaway**: **A clean merge proves that nobody edited the same lines. Only the compiler says whether the two sides still fit, so name no tip it has not seen.**
