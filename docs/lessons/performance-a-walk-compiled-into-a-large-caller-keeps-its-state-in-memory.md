# Performance: A walk compiled into a large caller keeps its state in memory

**Date**: 2026-12-22
**Lesson**: Give a hot loop a function of its own when its caller is large: inlined there, it competes with the caller's live values for registers and loads and stores its own state at every element. Pass it copies, not addresses, of what it changes.

**Why**: A loop over a tree holds five or six values (the node, the root, a count, the filter's id, the output). In a small function they stay in registers. In `querySelector`, with the parsed selector, the matcher, the plan and four deferred clean-ups live across it, some are spilled, and each element pays the loads and stores. An address that escapes does the same in any function: once `&walk` was passed to a function that was not inlined, every field of the walk lived in memory for the whole loop.

**What Happened**: Lane sel667 made queries that end early walk 64 elements before they look for a list. The walk was right and visited no element more, yet `querySelector('li')` read 1 to 4% dearer than before. The profile's functions said only "querySelector +595, walkMatches -572". The inlined frames showed the loop itself: `next` and `testEach` took 130 to 610 instructions a query more for the same elements. Earlier in the round the same walk had cost 10 more an element because one cold path took its address.

**Fix**: `noinline` on the two walk functions; the cold path takes a copy of the walk and hands it back (`var rest = walk.*; defer walk.* = rest;`); a class filter's id is read once before the loop. The same case then read 3% cheaper on a changing page and level on a still one.

**Takeaway**: **When a loop moves into another function and gets dearer with the same visits, compare instructions an element by inlined frame, then look for spilled state: a large caller, or an address that escapes.**
