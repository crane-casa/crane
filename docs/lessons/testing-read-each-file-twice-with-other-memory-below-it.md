# Testing: Read Each File Twice, With Other Memory Below It

**Date**: 2026-12-25
**Lesson**: A C library that reads a variable which nobody wrote gives an answer that is wrong and quiet. Two readings of one file, with two fillings of the stack and of the heap, show it.

**Why**: No check of the compiler is there for it in a build that ships: any bits are a float, and an unwritten one is as good as another. A test that compares with a fixed answer passes as long as the stack happens to hold zeros there, and it most often does.

**What Happened**: `transform="translate()"` in an SVG picture moved what it held by 3 pixels: the library went on with two numbers that were not there, and took them from the stack (GitHub #1573). A page can draw such a picture into a canvas and see where it stands. The formats that came before it had been read twice, but with another heap alone, and SVG not at all. It was found by setting 111 small drawings beside Chrome.

**Fix**: `expectSound` (tests/platform/img171_picture_checks.zig) fills the 256 KB below it with one byte and reads the file, fills them with another and reads it again, from a heap that is full of something else, and compares every pixel. 0x41 is a good second byte: as a float it is 12, which is a place in a picture that can be seen. The campaign of damaged pictures does the same with each file.

**Takeaway**: **A decoder's answer is a function of the file alone. Fill the memory below it with two things, and compare.**
