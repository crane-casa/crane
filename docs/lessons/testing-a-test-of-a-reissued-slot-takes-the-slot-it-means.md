# Testing: A test of a reissued slot takes the slot it means

**Date**: 2026-12-22
**Lesson**: A test that needs a freed slot to be issued again takes every free slot before it first; "free one, make one" holds only in a process that has made nothing else.

**Why**: Which slot comes next is the allocator's choice: the lowest free one of the bucket's claim. In a process of its own the slot a test has just freed is the lowest. After other tests of the same process, or nine earlier runs of the same test, lower ones are free, and the object the test makes lands on one of them.

**What Happened**: Ten tests freed an object and took the next one of its type to have its address. Each passed alone. When buckets began to claim their slots a word at a time, one of them, `tests/v8/exitleak1_teardown_wrap_test.zig`, failed under `test-verify`, which runs a test ten times in one process, and only on macOS. The usual repair, 8 or 32 filler objects, is a guess at how many slots are free.

**Fix**: `freed_slot.next` (`tests/v8/freed_slot.zig`, `tests/html/freed_slot.zig`) takes each slot the heap issues before the freed one, at most as many as the type's spans have free, and leaves the freed one next. The test makes its object and lets the others go. A slot that never went back to the heap still fails the test, by name.

**Takeaway**: **The precondition of such a test is an address. Make it true by taking what comes before it, never by counting fillers.**
