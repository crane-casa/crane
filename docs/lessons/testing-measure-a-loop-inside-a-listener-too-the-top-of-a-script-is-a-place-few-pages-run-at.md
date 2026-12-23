# Testing: Measure a loop inside a listener too: the top of a script is a place few pages run at

**Date**: 2026-12-22
**Lesson**: A benchmark's loop runs at the top of a script, where an engine may do its housekeeping at every call's return. A page's loop runs in a load listener, a message or a timer, often inside one native call, where it may not. The same calls can cost ten there, or a thousand times as much.

**Why**: Crane lets the native half of a dead object go at a binding's return into script, and which returns count depends on what is below them: at the top of a script all of them, inside a callback only for what was made since that callback began. A native loop that calls back - a tree walker's filter, the host microtasks of one checkpoint - returns to script at none of them until it is over. What waits in the meantime must cost nothing by waiting.

**What Happened**: GitHub #874. The suite's row for 20,000 mutation deliveries costs 14,700 instructions each, and where they go was read for weeks. A profile of the same page inside a listener, made to compare two builds, took a minute a launch: 2.3 million instructions a delivery, 10 million after three rounds. Every callback's first binding looked at everything the callbacks before it had dropped. A tree walker with a filter that makes one object a node did not end within 200 seconds at 160,000 nodes, where Chrome takes 9,000 instructions a node. No row, no test and no WPT file had such a loop.

**Fix**:
1. For a row whose steps call back into script, a second form of it whose loop runs in a listener that native code calls (`workloads/native-loops.html`).
2. Count it at two sizes, the second at least four times the first and larger than a young generation: a cost per operation that grows is the finding, whatever its size.
3. In the engine: what waits for an outer frame is asked about when control is back there, by the frame that owes it, and never by each inner frame that begins; and pin it by counting the questions.

**Takeaway**: **Run every loop once at the top and once inside a listener, at two sizes: a cost that depends on what is below the loop on the stack is seen in no other way.**
