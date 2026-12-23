# Performance: A rare case in line makes the common path save its registers

**Date**: 2026-12-22
**Lesson**: A function whose common path is a few loads and stores pays for the registers of its rare case at its first instruction, on a processor that has few of them. Put the rare case in a function of its own and end the common one with the call to it.

**Why**: A compiler saves the registers that a function needs at its entry, whichever way the function goes then. On x86-64 a function has nine to use without saving them, so one rare branch with some arithmetic in it is enough. arm64 has twice as many, and the same source may save none there: a count on one processor says nothing about the other.

**What Happened**: Lane parse2 (GitHub #651): `NodeBase.linkChildBefore` writes four links. A parent that keeps the count of its children, which few do, has it moved after them; that code was in line, and looks for the count in the node's rare block with a population count. On x86-64 every link and every unlink of a node, of every parent, began with seven pushes and ended with six pops: 15 of the 40 instructions of an append, three of which any function with a frame pointer has. On arm64 the two functions saved nothing, so the counts there showed no reason to look. The profile showed a small function called a hundred thousand times that did not look slow.

**Fix**:
1. Ask for the rare case first, and leave: `if (self.rare.block != null) return self.linkCounted(child, before);`. The call is the last thing the function does, so it needs no register saved.
2. Keep one body: the links are written by one in-line function (`linkIn`), which both the common form and the counted one call.
3. Read the machine code of the hot functions on both processors: `objdump -d` of the release build, from the symbol's address on. Pushes at the entry of a function that calls nothing on its common path are the sign.

**Takeaway**: **Look at the first ten instructions of a hot function. If they save registers that its common path does not use, its rare case is in the wrong place.**
