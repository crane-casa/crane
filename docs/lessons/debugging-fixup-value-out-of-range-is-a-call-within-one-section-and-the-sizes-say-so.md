# Debugging: "fixup value out of range" is a distance the assembler could not write, and the sizes in the last program that linked say which

**Date**: 2026-12-23
**Lesson**: When an unoptimized arm64 build ends with `error: <unknown>:0: fixup value out of range`, measure the last program that still linked before you choose the cure: the size of the compiler's own section against 128 MiB (a call), and its largest function against 1 MiB (a branch, an `adr`, a literal).

**Why**: Zig writes all functions of a program into one section. LLVM's assembler resolves a call within a section itself, so the linker, which could put a longer jump on the way, never sees it. The message names no function and no place, and it comes after the whole compile. Two different distances give the same text, and a section for each function cures only the first.

**What Happened**: GitHub #935: tests/html was not made on arm64 Linux any more. The program had grown from 110 to 128 MiB of Zig code in one night, 13.5 of them in the bindings' direct members. The same program held one test function of 1.10 MiB, so both causes stood to reason. The section stood at 128.0 MiB in the largest program that still linked, and that function was already over 1 MiB in it: the call was the one.

**Fix**: `kit_build.zig` `sectionPerFunction` and `build.zig` `giveFunctionsTheirSections`: every unoptimized program of an arm64 ELF target is compiled with a section for each function. x86-64 calls reach 2 GiB, and Mach-O leaves every call between two functions to the linker.

To show that no other target's command line changed, compare the build's configuration (`zig build --print-configuration-path`) before and after. It holds every step's settings and compiles nothing. Its records have padding that is never written: a few bytes that differ and are the same three at every place are that, not a setting.

**Takeaway**: **A limit that an instruction has is reached by growth and not by a change: the size of the last good program names the cause, and the commit that broke it does not.**
