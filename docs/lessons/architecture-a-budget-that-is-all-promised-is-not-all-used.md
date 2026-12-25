# Architecture: A budget that is all promised is not all used

**Date**: 2026-12-24
**Lesson**: Where a limit is shared out in promises, "nothing is left to promise" says nothing of what is in use. Before anyone is refused, the promises that nobody uses come back: the asker's own first, then the others'.

**Why**: Every agent's heap ceiling is a grant from one budget for V8's one 4 GiB cage, since V8 ends the process when the cage is full. A grant is taken before the memory is, so the sum of them is always more than the heaps: the first agent of a process is promised 1400 MiB, and an ordinary page uses 20. The rule for ending an agent looked at the grants alone.

**What Happened**: Chrome's young generation is 96 MB for each page and Crane's 24, and the question was what 96 would cost (GitHub #1178). Speed and memory were measured over the whole suite and looked good. Then ten tabs that each made objects for two seconds were loaded into one process, and one of them was ended as out of memory while the process held 600 MB (GitHub #1243). A young generation's next step is charged before V8 can take it; with nothing left to promise there was no charge, and an agent whose step could not be charged was ended. The default had the same fault further on: of forty such tabs, each with an agent of its own, three and eight were ended.

**Fix**: `src/runtime/engines/v8/cage_budget.zig` and `memory_limit.zig`:
1. A young generation's step that finds nothing free comes off the ceiling of the agent's own old generation, as far as that is above twice its heap and above its pages. V8's limit goes down with it, and an old generation that needs that room after all asks as at any ceiling.
2. What is still missing comes out of a small overdraft, and past that out of what the others have to spare. They give it back at their next collection, a young one too, of which a busy agent has many in a second; an idle one is nudged. The agent waits for them in the collection's callback, two seconds at most.
3. What V8 fixes when the agent is made (the most that its young generation may come to) is settled by what is free then: all of the build's value while sixteen agents could have as much, then a half, then a quarter.
4. An agent is ended only when all of that gave nothing. Then the others use what they have.

The first step does nearly all of it: up to 120 such tabs none was ended, in any size, and none had to ask the others.

**Takeaway**: **Before a budget refuses anyone, ask who holds a promise and does not use it, the asker included. And measure a limit with as many users as will share it: one page alone never saw this one.**
