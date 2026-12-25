# Architecture: An address says where to look, not what was there

**Date**: 2026-12-24
**Lesson**: A key with addresses in it finds an entry quickly, because the entry is compared in full afterwards. Remembered after the entry is gone, the same key says nothing: the allocator gives the address to the next object.

**Why**: While an entry lives it holds the objects whose addresses are in its key, so no other object can have them. A list of what was let go of holds nothing, which is its point. A page that makes a value and drops it at every turn then has a handful of addresses going round, and each new value has the key of an old one.

**What Happened**: The cache of computed styles got a list of the keys that it had let go of, so that a page which comes back to a state is given more room (GitHub #1086). The parent's custom properties and inherited values stand in a key by address. A page of two elements with one custom property that moved never came back to anything, and had its cache doubled from 500 entries to 8,000: 24 MB where it had been 13. A style attribute made it worse. Its entry has a second key without the attribute's content, which all rows share, and each row counted as one that was asked for again. The page's instructions had been counted before and after, and were better. The memory stood in the next column of the same table, and nobody read it.

**Fix**: What is remembered is a trace: the key with a number of each shared object, which the object keeps for good and no other gets (matched_properties_cache.zig `traceOf`). Only an entry that could have answered leaves one. And the room is bounded by what the page asks for at once, so that a page of two elements cannot have a use for thousands. tests/html/bst598_cache_room_test.zig holds it, for values that never come back, for values that do, and for a page with two states.

**Takeaway**: **Whatever outlives an object must not know it by its address: give it a number. And read the memory beside the instructions of every row that you count, against the build before.**
