# Debugging: One function at another copy's address gives its unit the whole program

**Date**: 2026-12-24
**Lesson**: Debug information finds the source of an address through the ranges of its units, and those are made from where the link put each unit's functions. If one of them got the address of a copy in another library, the unit reaches from its own code to there, over everything between, and a trace gives its lines for functions of other files.

**Why**: A function of a C++ header is compiled into every object that uses it, and a link keeps one copy for all of them. A tool that then writes the debug information (dsymutil, from the table of symbols) is told one address for the function and moves the description in every unit to it.

**What Happened**: The release crane for macOS became one optimized object (GitHub #790), whose names that the native libraries use had to stay visible to the last link. A dozen of those were functions of C++ headers of which V8's archive has copies as well. The link took the archive's, 40 MB away. Every trace of a crash in Zig then said `v8_wrapper.cpp:32887`, with the right function name, because names come from the table of symbols and lines from the units. All tests passed, and so did the crash that the release tool provokes on purpose, which asks for the check that failed and for the end of the process. It was seen when that crash's trace was read.

**Fix**: A function that the libraries define themselves is not kept for them (tools/release/taken_symbols.zig, `Taken.next`): the program's copy is its own. The trace of `crane --smoke-crash=hot-check` then names src/infra/list.zig and tools/crane.zig, on both kinds of Mac.

**Takeaway**: **When a trace has the right name and the wrong file, print the ranges of the unit that it names. One that is larger than its code has a function that is not where the unit is.**
