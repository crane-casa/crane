# Architecture: A Word Stale Pointers Read Means the Same for Every Later Tenant

**Date**: 2026-12-22
**Lesson**: Freed memory may be asked "are you still the one I knew?" only at a place that every later owner of that memory writes in the same way.

**Why**: Crane checks a stale `Instance` pointer by its generation. That works because the question stays answerable after the free: the slot had its own class, so whoever took it next was an Instance too, and wrote its own stamp in the same word.

**What Happened**: Part C of GitHub #680 put a node's Instance, stamp and State into one block. A block of a general size class could have been given to anything next, and a page's bytes at the stamp's place could have equalled an old generation. Three facts together keep the question safe:

- a span keeps its bucket for as long as the heap lives, and the node partition's buckets hold nodes alone, so the word at 24 is a node's stamp whoever has the block;
- the free zeroes the block and leaves that word, as a dead stamp;
- a span given back to the system reads zero there, which is dead as well. The bug-finding heap makes such a span inaccessible instead, so there the reader asks the heap first (`heap.stamps_ask_first`).

The tests follow a stale pointer through each of these: it reads dead after the free, the next owner's generation once the block is issued again, and dead when the span has gone back (`tests/runtime/parse2_one_block_test.zig`, C2 to C4).

**Fix**: Before two objects share an allocation, list the words that are read after the free, and for each say who writes it next: the free, the next owner, the system. If one of them may write something else, the word does not go in.

**Takeaway**: **A generation check is a contract with every later owner of the address. Keep the word where the allocator, and not a convention, guarantees who comes next.**
