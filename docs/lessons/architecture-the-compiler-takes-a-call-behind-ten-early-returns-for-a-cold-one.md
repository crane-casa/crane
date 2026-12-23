# Architecture: The compiler takes a call behind ten early returns for a cold one

**Date**: 2026-12-22
**Lesson**: Whether a function is put in line in its only caller is decided by how often the compiler guesses the call is reached, and each early return before it halves that guess. A hot path of small questions and `orelse return` is cold to it, and falls apart into calls when something elsewhere changes. Say `inline` in the source on every step of such a path.

**Why**: Without a profile LLVM guesses each branch near even. A call site it takes to be reached fewer than 2 times in 100 entries of its function is cold (llvm/lib/Analysis/InlineCost.cpp, `isColdCallSite`, `cold-callsite-rel-freq`), and for a cold one `updateThreshold` takes away every bonus, the one for the last call to a local function too: what is larger than a few instructions stays a call, even with one caller. Eight or ten questions before a call are enough, and the questions of every function put in line above it count as well. So one more early return in a function far away moves a path over the line, with no line of the path changed.

**What Happened**: GitHub #650. A stack that made elements faster made two rows slower that make none: a dispatch to twenty listeners 56,343 instructions for 54,112, a `queueMicrotask()` 2,870 for 2,740. The first reading named two functions that had become symbols of their own; put in line by the source, they gave the microtask back and changed nothing in the dispatch. Counting both builds by function named the others: `invoke_handleEvent`, a generated wrapper of one line, and `callKnownFunction`, each with one caller, 143 instructions a listener call. Nothing in them, in their caller or in what they call had changed.

**Fix**:
1. `inline fn` on every function between the hot caller and the one call that does the work, generated wrappers included (change the codegen).
2. The long way, what the short one does not cover, is a function of its own: then nothing that grows there is weighed with the short way.
3. Count the row by function on both builds, tip less base (`perf record` with each sample's instructions, divided by the operations): a function that is there on one side only, and whose caller is smaller by nearly as much, is this and nothing else. `nm -C -S` on the two programs says it at once.

**Takeaway**: **A row that is slower with none of its code changed is a path that the compiler no longer puts in line: compare the two programs' symbols first, and leave no step of a hot path to the compiler's guess.**
