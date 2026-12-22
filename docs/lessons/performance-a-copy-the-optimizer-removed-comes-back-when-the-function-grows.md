# Performance: A copy the optimizer removed comes back when the function grows

**Date**: 2026-12-22
**Lesson**: A struct of 128 bytes or more handed over by value costs nothing only while the optimizer proves that nobody writes the original. That proof has limits, and a change elsewhere in the same function can pass them. Pass a pointer where the value already has a place to live, and the cost no longer depends on the compiler.

**Why**: In Zig, `const p = f() orelse block: { ... break :block q; }` and `if (state.cached) |cached|` copy the whole value. LLVM removes such copies in a small function. In a large one its memory analysis gives up earlier (it looks at a bounded number of instructions), and each copy becomes a call of `memcpy`. No line that copies was touched, so the diff shows nothing.

**What Happened**: Lane bst598 (GitHub #598) added a question at the top of `dom.style.engine.readStyle`, asked only by script's own reads. The style walks, which never ask it, paid 1 to 2 percent more: `style.geometry-read-ancestor-toggle-3000` 1.022, with ranges that did not overlap. Two guesses were wrong: the question itself (it is one test of a flag), and one large optional copied in the new code (moving it out of line took off a part, not the rest).
- An exact trace settled it: one operation of each build stepped instruction by instruction, the instructions counted by function. Of 5,752 more an operation, 5,559 were in `memcpy`, called 184 times instead of 83.
- The caller of each call, from the same trace, was two lines of `readStyle`: the 200-byte `Prepared` record, out of the reader and into a local, at every element. It had been written that way for weeks and had cost nothing.
- The same trace showed two costs that no change had made: `memset` at every element, for a buffer its read never used, and a timing probe started and ended at every element. With the copies and both of those gone, the row went from 1.022 to 0.901 of its base.

**Fix**:
1. Count calls, not only instructions: compare the two builds function by function, and look at `memcpy` and `memset` first. A sampled profile hides them, because their time is spread over every caller.
2. Take the call's address from the trace and ask `addr2line -i` for the line. The line that copies need not be in the diff.
3. Give the value one place and hand out a pointer: `prepare(..., into: *?Prepared) Error!*const Prepared`, `if (state.cached) |*cached|`. Check what can replace the value while the pointer is held.
4. A buffer declared `undefined` in the same function is the same kind of cost: ReleaseSafe fills it at every call, used or not. Declare it in a small function of its own (the approval of 2026-11-06), and pass it in.

**Takeaway**: **When a hot function gets slower in lines the diff does not touch, count its `memcpy` calls: a by-value copy the optimizer used to remove is back. Pass the pointer, and the next change cannot bring it back.**
