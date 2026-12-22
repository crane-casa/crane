# Testing: A weak definition in the program does not beat a system library's on macOS

**Date**: 2026-12-21
**Lesson**: To put a function of the test executable in front of the C library's, define it strongly. A weak definition works on Linux and does nothing on macOS: the static link already binds the program's calls to the library's, so ours is not even in the binary. Give a test that needs its own version a pointer inside the one definition, not a second definition.

**Why**: On ELF the executable's own definition comes first, weak or not. The Mach-O link compares the two when it resolves the name, and there a strong definition in a library is taken before a weak one in an object. Nothing warns about it.

**What Happened**: GH #734. The testing platform defined getaddrinfo weakly, because tests/fetch exports a getaddrinfo of its own. It passed on Linux. On macOS both tests failed ("expected 5, found 0", and curl's "Could not resolve host" for a name we answer).
- That first macOS failure was the "red" run, so it looked right. It was red because nothing of ours was linked, not because the answer was missing.
- The next fix read it as dyld's doing (dyld settles exported weak definitions between images) and hid the symbol. The green run failed exactly as the red had. dyld never had a choice: `nm -m` on the linked tests showed `(undefined) external _getaddrinfo (from libSystem)`.

**Fix**:
1. One strong definition (src/platform/adapters/testing/host_lookup.c). tests/fetch puts its stub in front of it through `platform.adapter.setResolver`, for one test at a time.
2. The proof quotes `nm` on the linked executables: `T _getaddrinfo`, not `U`.

**Takeaway**: **When a symbol of the program stands in for a system library's, read the linked binary for whose symbol it is, on each system, before believing a red or a green.**
