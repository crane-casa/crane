# Architecture: One object with an external pointer keeps a table segment that every full collection sweeps

**Date**: 2026-12-22
**Lesson**: Whatever V8 keeps for the embedder's address (a Foreign: a message listener, a callback's data) has an entry in the isolate's external pointer table, and one live entry keeps a segment of 8,192. A full collection reads all of them, about 120,000 instructions, however small the heap is.

**Why**: The table is collected by segments. An isolate that is otherwise small has one or two, so one object that lives as long as the isolate, in a segment where everything else dies, can double what the table costs each collection.

**What Happened**: Round 5 of lane evt657 gave every agent V8's message listener, one call at the agent's beginning (GitHub #753). Nothing in a page showed it. The row that starts and ends workers rose by 1.09 million instructions a worker (7.7%), all of it on the worker's thread, in one function: `CompactibleExternalEntityTable::SweepAndCompactSegment`, 950,000 before and 1,917,000 after. A worker's end makes eight full collections (`endAgent` asks for two, and V8's `CollectAllAvailableGarbage` repeats each until its root count stands still), so the segment was swept eight times for a listener that heard nothing any more.

**Fix**: The agent's end takes the listener off with its other hooks, before it collects (`protocol_agents.forgetAgent`): the entry dies in the first of the eight, and the segment with it. The test counts the instructions of an agent's end with and without the hook (`tests/v8/evt657_r8_listener_end_test.zig`).

How it was found, in twenty minutes: a two-point count of one worker's life on both consoles, a branch-stack split by function on both, the difference sorted, and a debugger stop at `Heap::CollectGarbage` for who asks.

**Takeaway**: **What an isolate keeps for its whole life is paid for at every full collection, and most of all at its end. Take the host's own objects off V8 before the collections of an agent's end, and give a new per-agent object a row that starts and ends agents.**
