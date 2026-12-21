# Testing: A leak at the Browser's end can be a microtask the test never let run - bisect it one Browser per input

**Date**: 2026-12-21
**Lesson**: A native test that builds DOM in a connected document outside any task, and then ends its Browser, can see a "heap leak ... alive at the Browser's end" that comes from no code under test. The DOM's own steps queued a microtask that holds something, and the Browser ended before any checkpoint ran it. To find such a leak, give each input a Browser of its own and read the heap scope's warning count around each Browser's end. Chunks of inputs first, then the inputs of each leaking chunk one by one, then each piece of the leaking input removed in turn. Then make the test settle the loop before the end, as a page parsed from script would.

**Why**: A queued microtask (`event_loop.Microtask`) is a callback and a context, with no drop step. A Browser that ends with one still queued frees neither the context nor what the callback would have released. A test that parses natively and calls `browser.deinit()` is that Browser. From script, the checkpoint after the script runs the microtask first, so no WPT page shows it.

**What Happened**: Lane parse2 (GitHub #651, round 2) held DOMParser's and the fragment parser's new construction site to the old conversion pass with 3,000 fuzzed inputs, and checked each path alone to its Browser's end.
- Both paths leaked the same thing: 2 State blocks and 2 general blocks of 48 B.
- A count of live blocks taken between parses named inputs that leaked nothing. A parse frees part of its tree later, in slices from the event loop, and fills caches, so a count between two parses is not a leak check.
- A throwaway probe re-ran the fuzzer's inputs in chunks of 100, one Browser per chunk. It compared `@import("root").logs.warnings(.heap)` before and after each Browser's end, then re-ran each input of a leaking chunk alone. Two inputs leaked, both document parses.
- Removing one piece of each leaking input at a time, at main as well, left `<svg><image>`.
- The SVG image element's insertion steps queue its fetch's update in a microtask (`SVGImageElement.queueUpdate`). That microtask allocates a 48 B context and takes an engine keep of the element. Nothing ever ran it.
- `tests/html/loop_settle.zig`'s `settle` before the Browser's end made both paths clean. The missing drop step is GitHub #702.

**Fix**:
1. Judge leaks only at a Browser's end, never by counts between operations.
2. To find the input: one Browser per chunk of inputs, then one per input in each leaking chunk, reading the heap scope's warning count around each end. Then drop one piece of the leaking input at a time, and keep the pieces whose removal cleans it.
3. Run the same probe at main before blaming your change.
4. A native test whose DOM steps may queue microtasks settles the loop (`loop_settle.settle`) before ending its Browser, with a comment naming the issue that would make a plain `deinit` correct.

**Takeaway**: **A Browser-end leak in a native DOM test may be a microtask the test never let run: bisect it with one Browser per input at main and at the branch, and settle the loop before the end as a page would.**
