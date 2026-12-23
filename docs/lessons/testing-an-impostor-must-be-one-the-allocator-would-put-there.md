# Testing: An Impostor Must Be One the Allocator Would Put There

**Date**: 2026-12-22
**Lesson**: A test that frees an object and lets "the next allocation" take its place proves something only while the allocator gives that place to such an allocation.

**Why**: Use-after-free tests free A, allocate B, and check that a stale pointer to A does not read B. The test chooses B by convenience. Which B can really have A's address is the allocator's rule, and it changes.

**What Happened**: When a node became one block (GitHub #680), a freed node's block began to come back to a node of its size class alone. Tests that freed a `div` and made an `Event` waited for an address that would never come, or passed without ever having had two tenants at one address. Tests that kept mock Instances on the stack asked their generation of a heap that had never issued them.

**Fix**: One helper says who may come next (`tests/html/freed_slot.zig` `nextNode`, `tests/v8/freed_slot.zig`): it allocates the kind of object that the freed one's bucket serves, until the address is taken, and fails when it is not. A test states the reuse it needs (`expectEqual(address, @intFromPtr(next))`) before it looks at the stale pointer. Stand-ins are slots of a real heap.

**Takeaway**: **Assert that the address was reused before asserting what the stale pointer sees; and let one helper know the allocator's rule, so that a change of it moves one file.**
