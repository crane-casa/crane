# Debugging: Two functions became one because an ELF linker ends a name at two at signs

**Date**: 2026-12-26
**Lesson**: A linker of ELF files reads `name@@version` as the default version of `name`. Two global functions whose names are the same up to the `@@` are one symbol to it. When both come from one object file it says nothing.

**Why**: LLD looks a global symbol up by the text before `@@` (`SymbolTable::insert`). A name in Zig can be any text, and a test's name is its sentence. As long as such a function is private to its file, no linker looks at its name. When a program is made in parts, a private function that another part calls becomes a global one.

**What Happened**: The first run of every suite with programs made in four parts ([the lesson on the parts](architecture-a-program-that-is-analysed-as-one-piece-can-go-through-llvm-in-several.md)) had three failures among 27,000 tests, all three on arm64 Linux: the stack ended. Each of the three tests called itself. "an object with an @@iterator is the sequence member" had a function of its own inside it, whose name begins with the test's. Up to the `@@` the two names are the same, so the call of the inner function went to the test. macOS has no versions in its names, and there the same tests passed.

**Fix**:
1. A name that the split makes visible has a `#` in the place of each `@`. Where two names would then be the same, the split refuses the file.
2. The checker, which shares no code with the split, compares the names of the parts with those of the file.
3. The small program of `zig build check-llvm-parts` has two such functions, and prints something else when one is called for the other.
4. After the link `llvm_parts linked` reads the symbols of the parts' objects and those of the program. Every function must be there, with its size, at a place of its own. This finds the next way to lose one, whatever it is.

**Takeaway**: **Whatever moves or joins machine code can lose a function without a word. Compare the functions before and after it, by name, size and place, in a check that runs with the others.**
