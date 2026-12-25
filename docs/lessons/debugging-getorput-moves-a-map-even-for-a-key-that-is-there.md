# Debugging: getOrPut() moves a map even for a key that is there

**Date**: 2026-12-24
**Lesson**: std's `getOrPut` makes room for one more entry before it looks the key up. A pointer into the map is dead after any `getOrPut`, whether it found the key or not.

**Why**: "Nothing was added" reads like "nothing moved". A map that is full at its load limit grows at the next `getOrPut` all the same, and every `getPtr` that somebody kept points into the memory it had before.

**What Happened**: The style invalidation keeps a table from the numbers of names to pointers into the map of what each name reaches (`invalidation.zig` `Numbers.Place.set`). When a rule came, the names were added to in place, and the table was made again only if a name was new or meant something else (GitHub #1136). A rule whose names were all there left the table as it was, and where the map stood at its load limit it moved the map. The next change of a class read freed memory. The change's own tests passed, since each adds few rules; a test of random pages, written for another cache, met it on the joined tree of that batch because a Debug build asks each question by the names' texts as well.

**Fix**: Ask `getPtr` first and call `getOrPut` only for a key that is not there; whatever makes a key come also ends the pointers. The test puts a hundred rules in one after the other, each followed by a change that is looked up: a map that grows by doubling is full at one of them, whatever else is in it.

**Takeaway**: **Whoever keeps a pointer into a map has to be told of each `getOrPut` on it, not of each new key. Test such a table with enough additions to pass a doubling, and compare its answers with the slow way in Debug builds.**
