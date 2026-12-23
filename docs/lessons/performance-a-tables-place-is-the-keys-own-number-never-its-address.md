# Performance: A table's place is the key's own number, never its address

**Date**: 2026-12-22
**Lesson**: A small table on a hot path that is indexed by an object's address costs what the heap, or the linker, decided. Give the object a number when it is made and index by that; keep the address for the comparison alone.

**Why**: Two keys that share a place cost the second one a look more, every time. With an address for a hash, which two share one is where the allocator put their records: it changes with a block allocated before them, or with a function the linker moved. With one launch as good as another, nothing in a measurement says that it is chance, because each launch of the same build gives the same number.

**What Happened**: getElementsByTagName()'s walk kept a page's element names in 64 places, by the address of each name's record. A branch that never touched it allocated one block earlier, and two rows of the suite read 5.2 and 6.3% more instructions, the same in every launch, with byte for byte the same code (GitHub #865). A search for the same shape found it twice more: in the walk of a selector list, and in the table that finds what a plain node's wrapper is made from, which is by the address of the interface's vtable, so by the linker.

**Fix**: A name's record has a number of its own, one of 64, in bytes its layout did not use. The 64 commonest names of real pages have one each, by a count of ten pages; a page's own names take theirs from the other end, in the order they are made. The vtable's table uses the key its interface's name gives at compile time, through a multiplier under which the 32 commonest node interfaces are apart in a table of every size. The tests count the looks: one an element.

**Takeaway**: **Search a hot path for `@intFromPtr` times a constant. Where it picks a place, the row it is on is a lottery that every build draws again: number the key instead, and give the common ones the numbers that do not meet.**
