# Testing: A library that is fuzzed in public is not fuzzed for our checks

**Date**: 2026-12-25
**Lesson**: "OSS-Fuzz runs it day and night" says nothing about undefined behaviour that OSS-Fuzz does not look for. Crane's release traps on more kinds than it does, and each of them ends the browser.

**Why**: The release compiles its C libraries with Zig's `trap` sanitizer, which is clang's `undefined` group. OSS-Fuzz's flags (infra/base-images/base-builder/Dockerfile, `SANITIZER_FLAGS_undefined`) are a list, and four kinds of that group are not in it: a float cast to an integer that cannot hold it (`float-cast-overflow`), a misaligned pointer (`alignment`), a sum with a null pointer or one that leaves its object (`pointer-overflow`), and null for `memcpy`'s arguments (`nonnull-attribute`). A library may do all of these in every run of its fuzzers, and nobody hears of it. And some libraries are fuzzed by nobody: NanoSVG is no project of OSS-Fuzz.

**What Happened**: An SVG picture of one line ended the browser, `<rect fill="rgb(9999999999%,0%,0%)"/>`: NanoSVG casts the percent to an unsigned int. So did an arc with radii of 1e30, and an opacity of `0e999`, which is zero times infinity. Reading for one kind of cast found all three in ten minutes. A campaign of changed files over thousands of real pictures then found the same crash a hundred times in 40,000 turns, and nothing in libwebp, dav1d, libjpeg-turbo and Expat in millions.

**Fix**: For a C library that reads a stranger's bytes:
1. Read its source once for the four kinds: `grep "(int)\|(unsigned"` next to floats, casts of a byte pointer to a wider one, `memcpy` with a length that can be 0.
2. Give it changed files on the build that ships, not on a debug one (`zig build damaged-pictures`), and through a malloc whose blocks end where memory does (`damaged_pictures_guarded`): no sanitizer of the release sees a write behind a block.
3. Never turn the check off for it. Give the library numbers that it can bear: `svg.c` has forms of its own of the five functions whose results it casts.

**Takeaway**: **Before you trust that a library is fuzzed, compare what its fuzzers look for with what your build stops at.**
