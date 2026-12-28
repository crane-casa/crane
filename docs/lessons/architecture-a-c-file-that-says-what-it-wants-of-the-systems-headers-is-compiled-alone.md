# Architecture: A C file that says what it wants of the system's headers is compiled alone

**Date**: 2026-12-27
**Lesson**: Sixteen C files compiled as one read their headers once, a third of the work. A file that sets a macro for the headers before its first one gets something else there than it asks for, and nothing says so.

**Why**: glibc's headers read `_FILE_OFFSET_BITS`, `_POSIX_C_SOURCE`, `_GNU_SOURCE` and their like the first time that they are included. In a unit the file before has included them.

**What Happened**: BoringSSL's and mbedTLS's files were put into units of sixteen (GitHub #1453). Everything compiled, linked and passed. The comparison of the libraries function by function showed `fopen` in BoringSSL's `BIO_new_file` where `fopen64` had been, and `signal` in mbedTLS where the one of System V had been. A third one, `_BORINGSSL_PROHIBIT_OPENSSL_MALLOC`, had stopped doing what it is for.

**Fix**:
1. Such a file is on the list of those that stand alone (`crypto_alone`, `mbedtls_alone`).
2. `tools/c_units.zig` reads each file of a unit, and `zig build check-c-files` fails with the name of one that sets a macro with an underscore before its first header. A new version of a library cannot bring one unseen.
3. A unit is compiled with `-Werror=macro-redefined`. On macOS a header that one file of dav1d reads gave `ALIGN` another meaning for all files behind it. That one did not compile; in BoringSSL `l2c` had two meanings in one unit, and that one did. It was seen by the first compile on macOS, when two systems had passed: a change of how something is built is compiled on each system before it counts as done.
4. Two builds of a library are compared by what each function does (its instructions, and the names that it calls), not by whether both work.

**Takeaway**: **What compiles and passes is not yet the same program: compare the functions, and make the build look for what the compiler accepts without a word.**
