# Performance: A function with one caller is compiled for that caller

**Date**: 2026-12-23
**Lesson**: While a function has one caller, the compiler makes it for the arguments that caller gives, through a hook too. A second caller takes that away without a line of the function or of the first caller changing. Count the first caller's row again, and give it an entry of its own where the constant is worth it.

**Why**: LLVM follows an argument that is the same at every call into the function and drops each branch it decides. A hook does not hide it: a table of function pointers written once, with constants, is read as one. A diff shows none of this. The new caller is counted and is fine, and the row that got slower belongs to a change nobody links to it.

**What Happened**: Lane ins653 (GitHub #856, #653): a class list's changes went to `Element.setValueDirectly(element, name, value)` through `dom.element_attributes`. The class list was the only caller, so the function was made for the name `class`: no question about the name was left in it, and its place in the table of attribute steps was one address. Then other setters came to use it. The suite's row dom.class-list took 71 more of its 1,338 instructions a call in a function no commit had touched, and 1.087 in all in the train's cost pair.

**Fix**:
1. Step one operation of the row through the two frozen consoles, instruction by instruction (`perf` samples of a loop this short put the difference on the wrong functions), and read the two listings of the function that grew side by side. Constants in one (`mov $0x14,%edx`, a compare with a fixed address) and registers in the other say what was lost.
2. Give the caller that is hot its own small function which passes the constant: an `inline fn` with the body, and one entry for the hot name beside the one for any name (`setClassDirectly`, `setNumberedDirectly`). 22 lines, and the row was 1,328.

**Takeaway**: **When a hot function gets its second caller, count the first one's row again: what it lost is in no diff.**
