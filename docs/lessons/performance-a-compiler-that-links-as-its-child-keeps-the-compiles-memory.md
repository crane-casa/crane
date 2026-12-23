# Performance: A compiler that starts the linker as its child keeps the compile's memory until the link ends

**Date**: 2026-12-23
**Lesson**: One compile step with link-time optimization holds two programs' memory at once: the compiler's, which nothing reads any more, and the optimizing linker's. Let the compile end with LLVM's code (`getEmittedLlvmBc`) and make the link a step of its own, an executable with no root file. The program comes out the same, byte for byte, but only if the link line has the same order.

**Why**: Zig starts `ld.lld` as a child process and waits for it. Its own memory goes back to the system when it ends, and not before. And what an archive gives a program stands where the linker read the archive: `std.Build` puts what a program links on the line first, then what each of those libraries links in its turn, and the compiler puts the program's own code behind all of it. A link step of one's own has that code as an input like any other, so a library's own library lands behind it.

**What Happened**: GitHub #970. A release crane took 30 GB of its host, 16 for the compile and 14 for the link beside it, where 16 at a time are enough. The first two-step crane had the same 142,583 functions with the same sizes and was not the same program: nghttp2, which only libcurl links, stood after Crane's code. Two wrong turns before that: a root file for the link step, however small, adds debug information of its own, and `.bc` as an object's name makes the compiler compile it again.

And one after it was handed in. Zig keeps the graph that it reads first of a program's modules (`std.Build.Module.getGraph`). The two-step program is read when it is made, and the production WPT runner got its options module after that: its build stopped within a minute with "attempt to use null value" from Zig's build runner. The crane, whose bytes had been compared, has no such module; the runner itself had not been built once. `checkLateModules` finds it in every configuration now. A change that says "for each of these programs" is shown on each of them.

**Fix**: `build.zig` `addProgram` and `addLinkOf`. `tests/wpt_runner/build_mode.zig` `checkLinkTimeOptimization` fails the configuration when a program is optimized at its link by the process that compiled it.

To say why two programs differ, compare the names and sizes of their functions first, then the order (`readelf -sW`): the same set in another order is the link line. And two builds made on two hosts are not the same file even then: Zig compiles its libunwind once for a host, and its debug information names the directory of the build that asked first. Without debug information and build ID (`objcopy --strip-debug --remove-section .note.gnu.build-id`) the two were equal, all 133,259,656 bytes.

**Takeaway**: **Read a build's peak as a sum over the processes that live at the same time, and ask of each what it still needs.**
