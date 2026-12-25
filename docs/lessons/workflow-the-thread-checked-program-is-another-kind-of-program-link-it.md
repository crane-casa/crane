# Workflow: The thread-checked program is another kind of program: link it before you hand in

**Date**: 2026-12-25
**Lesson**: Under `-Dsanitize-thread` a program on x86-64 Linux may lie anywhere in memory, as no other of our programs there may. An object that was not compiled for that links into all of them but this one.

**Why**: Zig makes position-independent code for x86-64 Linux by itself where a module links the C library of GNU, and so for each C file of ours. An object made with `b.addObject` from a Zig file that links nothing is made for a fixed address, and nothing says so. macOS and arm64 Linux have no such difference, so nothing shows there.

**What Happened**: The JPEG kernels for processors with AVX2 are such an object (`jpeg_kernels_avx2.zig`, GitHub #1175). Every test of the branch passed on x86-64 Linux, 26,000 of them, and the release was built and measured. The branch was handed in without its verify under the thread checker, which every branch with new tests owes. The next lane that merged it could link no thread-checked program with a page in it: 1,633 times "relocation R_X86_64_32S cannot be used against symbol '__anon_1293'; recompile with -fPIC".

Once it linked, the next thing of the same object stood behind it. In Debug on x86-64 Linux Zig makes an object with its own code generator, which writes empty entries into the table of addresses (`.debug_aranges`). LLVM's symbolizer, which the checker asks for each frame of a race that it knows, puts a warning on stderr for each of them, and the step that makes the startup snapshot allows nothing there. So the program linked, ran, found no race, and the build failed.

**Fix**: `.pic = true` for that module and `.use_llvm = true` for the object (`image_codecs_build.zig`). They cost nothing: the release object is the same byte for byte. What would have shown it, in the order of their cost:

- The object alone, in seconds: `zig build-obj <file> -target x86_64-linux-gnu -ODebug`, then `readelf -r` and a look for `R_X86_64_32S`. The release object has none, so ask the Debug one.
- The same object in a small program linked with `-fPIE -pie`, and `llvm-symbolizer` of the host asked for one address of it: anything on stderr is a failed step under the checker.
- One thread-checked program that has the object in it: `zig build test-verify -Dsanitize-thread -Dverify-files=<your test>` on x86-64 Linux.

**Takeaway**: **A new object file, a new library or a new build option is proved by linking each kind of program that takes it, and the thread-checked one on x86-64 Linux is a kind of its own.** The verify that a branch owes is not only for its tests' races: it is the one link that nobody else makes until the batch does.
