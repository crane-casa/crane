# Architecture: A runtime that is one object comes whole

**Date**: 2026-12-27
**Lesson**: A program that needs one function of Zig's compiler_rt has its `memcpy`, `memset` and `memcmp` as well, before those of the system's C library.

**Why**: Zig puts compiler_rt behind the C library on a link line, so that the C library's functions go first. But it is one object in an archive. As soon as a program needs a division of 128 bits the linker takes that object, and a definition in the program goes before one in a shared library, whatever the order was.

**What Happened**: Every release copied memory 16 bytes a step and compared it a byte a step, and every C program that links libcrane.a did so too, for its own code as well (GitHub #1220). The first repair kept compiler_rt out of the program's bitcode and trusted the order of the link line, which Zig's own source gives as the reason for it. A test that reads the names in the finished program was red still.

**Fix**: tools/release/host_runtime.zig makes a compiler_rt without what the C library has; tests/release/host_runtime_test.zig and counted_profile_test.zig read the names.

**Takeaway**: **What a program is made of is read off the program, not off the link line: `nm` it. An archive's member comes whole.**
