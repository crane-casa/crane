# Architecture: A function that calls itself has on the stack what it needs on the way back, and no more

**Date**: 2026-12-24
**Lesson**: Where functions call themselves for what is inside a thing, make each of them a thin one: the state of a level in one struct, and what is done before and after the inner call in `noinline` functions that have returned by then. Hold it with a test that measures the bytes of a level, for every kind of level.

**Why**: A frame is as large as all that its function ever needs, not what it needs during the inner call. A Debug build has a place of its own for every local and every value in between, so a function that grows by forty lines grows by hundreds of bytes at every level. A test that only lays out a deep page says nothing until the last byte is gone, and then the process has ended and nothing names the function.

**What Happened**: The layout makes at most 1,024 boxes in one another, so that a page of any depth is laid out within a thread's 8 MB (GitHub #830). A repair of margins beside floats (GitHub #1134) gave the two functions of a block a few more structs each. A box took 9,300 bytes then in a Debug build, and a page 900 deep ended the process. The layout's own rounds, hundreds of thousands of them, saw nothing: no page of theirs is deeper than twenty. Eight tests of whole pages did, a night later. The first repair split those two functions, and a box still took 5,600 bytes: the box builder's three functions came next, which the larger ones had hidden, and then the floats', the lines' and the widths' by content.

**Fix**:
1. The state of a level is a struct (block.zig `Midway`, `Children`; box_tree.zig `Runs`; inline.zig `Breaker`), and its steps are `noinline` methods. The function that calls itself is a loop over them.
2. What asks to be laid out in the middle of a long function is laid out before it: a float in a line has its size when the line's pieces are met, and the function that breaks the lines, 1,700 bytes of the stack, calls nothing that nests.
3. depth_test.zig measures it: a callback of the test's source notes `@frameAddress()`, two pages of 60 and 180 levels are laid out, and the difference is what 120 levels take. It does so for fourteen kinds of boxes, with a bound for a Debug build and one for an optimized build.

**Takeaway**: **A bound on the depth is half of a bound on the stack: the other half is the bytes of a level, and only a test that measures them keeps the next change from spending them. Measure every kind of level, since the largest one hides the rest.**
