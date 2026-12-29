# Architecture: What is found by its command needs words that stay

**Date**: 2026-12-28
**Lesson**: A build step, and a compiler that stays between two builds, are found by the words of their command. A path with a hash of the content in it is another word after each change.

**Why**: Zig's build puts what a step makes into a directory that is named by what went into it (`<cache>/o/<sum>/options.zig`). Whoever has such a path among its words, a program in its text or a command among its arguments, is another program or another command after each change of the thing, though it may only open the file later.

**What Happened**: Twice in one week. Each test program had the path of V8's startup data in its text: after an edit of the engine's adapter all of them were compiled again, and none of them was another program for it (GitHub #1936). Then the compilers that stay (`-Dstay`, GitHub #2036): one is found by its arguments, and one of the arguments of the adapter's own tests was an options module with that path in it. Each edit of the adapter began another compiler from nothing, beside the last one with its 4 GB. A question took 291 seconds in place of 4.8, and nothing said so, because the answer was right.

**Fix**: Give the thing one place. The programs get the startup data's path from the link, by a symbol (`src/runtime/engine_startup_of_tests.zig`). A compiler that stays gets the directory of each module that the build makes by a link whose own path stays (`tools/llvm_parts/settled.zig`). `zig build check-llvm-parts` counts how many compilers have been begun after each edit: no more than after the first.

**Takeaway**: **When something is slow only after some edits, compare the two commands word by word. A path with a hash of its content in it makes each edit a new thing, and the answer looks right all the same: only a count shows it.**
