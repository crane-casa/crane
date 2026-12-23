# Performance: What a walk does not read costs it when it lies between

**Date**: 2026-12-22
**Lesson**: Bytes added to an object that is walked in rows are paid for by every walk, whether it reads them or not: they push the next object away. Keep what only one kind of reader needs at a place of its own, and hold the distance between two neighbours in a test.

**Why**: The processor reads memory a line at a time, and reads ahead when the lines come at a steady step. A walk over neighbours that lie beside each other finds the next one there; every byte between two of them is read all the same, and past a certain step the reading ahead no longer keeps up. No instruction is added, so a count of instructions shows nothing, and a small page fits in the cache whatever its layout.

**What Happened**: Lane parse2 made a node one block of the heap (GitHub #680): its Instance, 32 bytes with the stamp, went from a table of its own to the front of the node's State. An element made and dropped took a third fewer cycles, and the cost pair passed. The rows that walk a large page then stood at up to 1.63 times their cycles in a quiet window, at 1.000 of their instructions (GitHub #877): `getElementsByTagName()` over 84,000 nodes, 793 to 1,291 million. The States of neighbours, 96 to 128 bytes, had lain side by side; now 32 bytes that no walk reads lay between each two, and twice as many misses were waited for.

**Fix**:
1. Read where the objects lie out of the running program, and time the same walk over those places alone: a program of thirty lines says within minutes whether the layout is the cause, and which other layout would cure it, before anything is written.
2. Keep what the change was for. A node is still one block in the heap's books: one allocation, one free, one place in the quarantine. In its span the Instances lie in front, 32 bytes each, and the States behind them, side by side (`heap.NodeParts`). Where the other part is, is three instructions from either.
3. Hold the distance in a test, with the reason beside it: the States of two nodes made one after the other are as far apart as a State is long.
4. A row whose cycles moved and whose instructions did not is a finding, not noise, until a quiet window has said so.

**Takeaway**: **Ask of each byte you put into an object that is walked: who reads it, and what does it push away?**
