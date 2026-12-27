# Debugging: A test that fails only without debug information can be the compiler's fault

**Date**: 2026-12-26
**Lesson**: Zig's own back end for x86-64 can take the wrong branch after `a == b` of two floats, when the answer is asked twice and the program has no debug information. Machine code is not the same with debug information and without it, so a fault of the compiler can be in one of the two.

**Why**: The answer of the comparison stays in the processor's flags until the branch. What is needed once more after the branch is stored before it, and for this kind of answer the storing is an `and` that sets the flags anew. The branch then reads those (Zig 0.17.1, src/codegen/x86_64/CodeGen.zig: `airCondBr` asks for the condition before `saveState` stores it). With debug information every answer that has a name is stored where it is made, for the debugger's sake, and the branch reads that.

**What Happened**: A round of random tables failed on x86-64 Linux and passed on arm64, passed with debug information, and passed in a release, each time with the same seed. A column came out endlessly wide: `if (is_all) 138 / count` had taken the count of the other branch, which is 0. Nothing in the source was wrong. The agents' builds had been without debug information for two days (GitHub #1453), and LLVM makes the code of every other target and of what ships.

**Fix**:
1. LLVM makes every Debug program without debug information, on x86-64 too (build.zig, `makeWithLlvm`). A program with debug information keeps the compiler's own back end.
2. tests/infra/float_comparison_test.zig asks such a comparison twice. It fails in a program with the fault, and says who made its code.

**Takeaway**: **When one seed fails in one kind of build and passes in every other, ask first what makes the machine code of each, and read the code of the one function: `zig build-exe` of twenty lines answers it in a minute, a search for a race never does.**
