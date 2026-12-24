# Performance: An object that leaves less garbage leaves more of them waiting for the collector

**Date**: 2026-12-24
**Lesson**: A young collection comes after so many bytes, not after so many objects. Make an object's JavaScript half smaller, and more of them wait at once, each with what it holds outside V8's heap.

**Why**: V8 collects its young generation when its space is full. What an object holds beside it (a handle, a native state, an entry in a table) is not in that count. V8 makes room for weak handles in blocks of 256, 10 KB each, and gives none back before the isolate ends: the most handles there ever were at once is what the page keeps.

**What Happened**: An `adoptedStyleSheets` array lost its private properties and an External, and a set of it fell to 0.29 of its instructions. The memory row of the page that makes 26,000 of them rose by 1.7 MB after a full collection. Nothing leaked: 87,000 arrays waited for a young collection where 54,000 had, each with two weak handles, and 704 blocks stayed where 446 had. Making small objects without an anchor had shown the same on four other rows a day before, and each time the first look was for a leak.

**Fix**: Count before looking for a leak: `heap -s <pid>` lists what malloc holds by size, and a column of 10 KB blocks is V8's table of handles. Then take a handle away: a value that another value of the object can lead to needs none (#1138: the Proxy in a field of its handler), and a traced reference's room does go back.

**Takeaway**: **When an object gets cheaper, ask what each of them holds outside V8's heap, for there will be more of them at once.**
