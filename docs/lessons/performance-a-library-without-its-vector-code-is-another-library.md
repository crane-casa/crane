# Performance: A library without its vector code is another library

**Date**: 2026-12-24
**Lesson**: Some C libraries are two programs under one name: portable C that is right, and the vector code that everybody means when they call the library fast. A build that takes the first alone is several times slower and says nothing of it.

**Why**: libjpeg-turbo's vector code is assembler for x86-64 and compiler intrinsics for arm64. Its own build looks for an assembler, and without one it goes on with the C files and one line in the output of a configuration that nobody reads. A build that names the C files itself does not even have the line.

**What Happened**: A JPEG took 59.9 million instructions in Crane and 5.5 million in Chrome (GitHub #1175), with the same library in both. The profile looked like a decoder at work: the inverse transform, the colour conversion, the samples brought to size. Each of them was the C version of a loop that Chrome's copy does sixteen samples at a time.

**Fix**: The library asks for its vector code through an interface of its own (jsimd.h, jsimddct.h: "can you do this one?", then "do it"). `jpeg_vectors.c` answers it with Crane's kernels in Zig (`jpeg_kernels.zig`), so the library's sources are as released, its checks stay on, and no target needs an assembler. The test holds the kernels to arithmetic written out in the test, not to the library's C: where a file's numbers are out of range the C wraps and the vector code saturates, and browsers show what the vector code gives.

**Takeaway**: **Before you profile a slow C library, ask what its fast build has that yours lacks, and look for the interface through which it asks for that.**
