# Testing: A quick loop counts the tests that ran beside those that the files have

**Date**: 2026-12-27
**Lesson**: A program that is changed in place can lack a test, or keep one that is gone, and then "all pass" says little: compare its tests with those of its files before it runs.

**Why**: Zig's compiler stays between two edits and changes the program that it made before (`-Dstay`, docs/building.md "A compiler that stays"). What a build from nothing cannot do, such a program can: be made of something else than the files.

**What Happened**: The trial of it gave five wrong answers in a day and a half, among some hundred and thirty questions.

| What it said | Why | What catches it at once |
|---|---|---|
| A test saw an empty environment | Zig's own linker tells the C library of a variable under one of its three names (`environ`, `_environ`, `__environ`) | ask the finished program which variables of a library it has a copy of, and the library for their other names (`tools/llvm_parts/aliases.zig`) |
| A test that reads the lines of its own stack trace failed | a program that was changed has names in it, not lines | nothing: the launcher says so under each failure |
| 161 tests did not run for an hour, and nobody was told | the trial had two programs of one directory under each other's names | the number of tests that ran, beside the number that the files have |
| A test of a deleted file ran twice, and failed | the compiler keeps the tests of a file that is gone | the same comparison, the other way round |
| 35 tests of a suite said that they were none, and others of it were another suite's | two programs that are both called "test" had one place: a build step that runs each time writes its files where the words of its command say, and what the files say that it names is no word of it. The later took the place while the tests of the earlier ran | a name of its own among the words (`tools/llvm_parts/given_once.zig`) |

And a sixth in its first two days of use, on December 28:

| What it said | Why | What catches it at once |
|---|---|---|
| Two tests ran into their time limit, and the change under them was right | the compiler writes a constant without a name once and knows it by its type and value; a union had lost its largest member, and its other values still lay as before | the tool reads the types of the program's sources, and lets the compiler begin from nothing when one of them may lie otherwise (`tools/llvm_parts/layouts.zig`) |

Every test that ran gave the right answer in the third and the fourth. Only a comparison by the names of the tests, made once an hour with a build from nothing, found the third.

**Fix**: With `-Dstay` the launcher reads the files of a program's tests, and those that its root takes for its tests (`tools/test_launcher/written.zig`). A test that no file has any more is not started. A program that lacks a test which one of its files has does not run at all.

**Takeaway**: **A quick loop may be slow, and it may call red what is right. It may not call green what did not run: count, and compare the count with something that the program did not say itself.**
