# Architecture: A C file's processor features are its module's, not its flags'

**Date**: 2026-12-25
**Lesson**: Under `zig build`, `-mavx2` among a C file's flags does nothing: the build names every feature of the module's processor to clang, the ones it lacks as well, and that decides. A library with vector code for several processors is one static library for each of them.

**Why**: Zig hands clang the processor of the module as a list of `-target-feature +x` and `-target-feature -x`, all of them. A flag of the file is read too, and the list wins. In a library that picks its code when it runs - libwebp has a file for SSE2, one for SSE4.1 and one for AVX2 - the AVX2 file then does not compile (`always_inline function requires target feature 'avx2'`), or, where its body stands behind `#if defined(__AVX2__)`, compiles to nothing: the program runs, its pixels are right, and nobody sees that the fast code is not in it.

**What Happened**: GitHub #171 added libwebp, whose makefiles give each of those files a flag (`-msse4.1`, `-mavx2`). One library with those flags failed to compile. Without the flags it would have compiled and decoded a lossless photograph with SSE2 alone.

**Fix**:
1. One module, and so one static library, for each level (`src/platform/kit/image_codecs/image_codecs_build.zig`, `buildWebp`): the target's query with `cpu_features_add`, and the files of that level alone.
2. The library's own switch says that the code is there (`-DWEBP_HAVE_AVX2=1`), to every file, for the file that chooses has the target's features.
3. Give each its name in the test that says which C libraries keep their checks (`kit_build.zig`): a new library is a new name there.
4. Look into what was built: `nm` on the program has `VP8LDspInitAVX2`, or a count of instructions with and without.

**Takeaway**: **When a C library's makefile gives one file its own `-m` flag, that file is a library of its own here. Then look for its function in the program: code that is missing makes nothing fail.**
