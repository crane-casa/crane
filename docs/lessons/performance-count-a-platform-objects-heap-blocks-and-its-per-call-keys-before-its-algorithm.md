# Performance: Count a platform object's heap blocks and its per-call keys before its algorithm

**Date**: 2026-12-20
**Lesson**: When making a platform object costs many times what the browsers pay, split the cost by kind of work before reading its algorithm: on the pool's Linux hosts the expensive parts were the heap blocks the object takes and the strings the binding remakes on every call, not the spec steps.

**Why**: Crane's heap is hardened: a block is zeroed on free, verified when it is issued again, and held in the task quarantine. Each block an object takes therefore costs about 800-950 instructions over its life, wherever in the code it is taken. The V8 binding also made each dictionary member's key from UTF-8 on every conversion, internalizing it and wrapping it in a Global. A key costs about 1.4 k instructions that way, which is more than most members' conversions.

**What Happened**: Lane node650 (GitHub #650) measured making and dropping platform objects at main 1054354ee on Linux. Two-point counts, branch stacks, and each function mapped to one part of the cost:
- `new Event('x')` cost 16.4 k against Chrome's 1.9 k. Of that, 4.7 k was the heap: five blocks, namely the slot, the State, the event's internal state, a copy of its type, and the argument's copy. The constructor's own spec steps were 1.1 k.
- Each dictionary member cost 2-3 k. `new Event('x', {bubbles, cancelable})` was 8.8 k above `new Event('x')`, and MutationObserverInit's seven members were 17 k of observe()'s 24.7 k.
- The issue's suspected cost, the external-memory report to V8 per object, was 0-0.3 k.

The fixes were the browsers' designs:
- Keys made once per isolate, as Blink's `FindOrCreateEternalNameCache` and Gecko's pinned atoms do.
- A boolean or number member read with no handle.
- The event's internal state and a short type kept in its State, as Blink and WebKit keep them in the Event object.

Each fix has a test that proves it engaged: keys made once (a per-isolate counter), and two heap blocks kept per Event (the heap's live-block count, 4.03 at main).

**Fix**:
1. Give each kind of object a micro case, and split its two-point count by part (binding, handles, spec steps, heap, wrapper, collection, teardown) with a stages file over branch-stack ranges (`tmp/node650/parts.txt`).
2. Count the heap blocks an object keeps: difference the heap's `live_blocks` over 1,000 kept objects. The heap's `total_allocations` misses blocks served from an agent's cache, so do not count with it.
3. Look for anything the binding remakes per call that the browsers make once: property keys, strings, Globals.
4. Only then read the algorithm's own steps.
5. Moving an object's state into its State block changes a layout that tests pin: grep for them before the gate. For an Event's state, these tests pin the layout: tests/dom/ev1_event_memory_test.zig (the sizes), tests/v8/wrap1_platform_anchor_test.zig (the state blocks V8 is told of), tests/dom/crash1_state_casts_test.zig (where an unchecked cast would read the state: a pointer, or for a level kept by value, the chain's live word), and tests/dom/rare1_sparse_rare_data_test.zig (the heap blocks an unwrapped click() event leaves at an engine-less page's end). Grep tests/ for `EventState`, `event_dispatch`, `stateBlocksOf` and per-event block counts before the gate, not after.

**Takeaway**: **On Crane's hardened heap a block costs about 900 instructions over its life, and a key remade per call about 1.4 k: count both before optimizing an object's algorithm.**
