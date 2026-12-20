# Performance: A per-byte loop in the V8 wrapper pays the C sanitizer on every byte

**Date**: 2026-12-19
**Lesson**: v8_wrapper.cpp is compiled with ReleaseSafe's C sanitizer in trap mode, even in the release console, so a loop that looks at one byte at a time costs about 17 instructions a byte. Scan a word at a time.

**Why**: Zig's ReleaseSafe gives C and C++ sources `sanitize_c` in trap mode, and the release console is ReleaseSafe. UBSan then checks every pointer step (`bytes + i`, pointer-overflow) and every signed add (`jo` after `wide += ...`). A two-instruction loop body becomes about 17, and nothing in the source shows it.

**What Happened**: Lane gebn1 (GitHub #551, #595) read one-byte String arguments with V8's one-byte copy, then counted the Latin-1 characters to widen with `for (i < chars) wide += bytes[i] >> 7`. Short arguments got faster (`hasAttribute('id')` -66, gebi -63). The Linux cost pair then put `query.matches-compound` at 1.30x and `query.qs-compound` at 1.06-1.08x. A bisect over the batch's consoles pinned it to that commit: `el.matches(<101-character selector>)` went from 2,320 to 3,984 instructions. A branch-stack profile put 2,034 in `v8_FunctionCallbackInfo_ReadArgument` itself, and its disassembly showed the counting loop at 17 instructions a byte.

**Fix**: Test for ASCII eight bytes at a time: `memcpy` each word, OR the words together, check `& 0x8080808080808080`. Count non-ASCII bytes one by one only for the rare String that has them. Pin it with a test of every length from 1 to 40, with a non-ASCII byte in the last partial word.

**Takeaway**: **In v8_wrapper.cpp (or any C source of a ReleaseSafe artifact) a byte loop is a sanitized byte loop: about 17 instructions a byte. Walk words, not bytes, and read the disassembly when a C++ fast path measures slower than it should.**
