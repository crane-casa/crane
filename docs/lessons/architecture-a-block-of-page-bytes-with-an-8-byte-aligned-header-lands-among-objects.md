# Architecture: A block of page bytes with an 8-byte aligned header lands among the objects

**Date**: 2026-12-21
**Lesson**: The general heap tells bytes from objects by a block's alignment alone. A header struct in
front of a string a page chose must stay below 8-byte alignment, or the page's bytes are allocated in
the objects range.

**Why**: The heap keeps bytes a page chooses in a range of their own, so that a stale pointer to an
object never reads them. `std.mem.Allocator` carries no type, so `runtime/heap/general.zig`
`partitionFor` decides by alignment: below a pointer's, the bytes range; otherwise the objects range.
`lint-objects-bytes` flags raw byte slices with an explicit 8-byte alignment, and allows
`alignedAlloc(u8, .of(Header), ...)`, where it cannot see what `Header`'s alignment is.

**What Happened**: Lane evt657 round 3 (GitHub #657) kept an event type's first 8 bytes in the header
of its owned copy, to compare types with one word: `{ len: u32, reserved: u32, word: u64 }`. The `u64`
made the block 8-byte aligned, and a custom event type - a string the page writes - moved to the
objects range. Nothing failed that the round ran: its own tests, and two cost pairs. The merge train's
gate found it, in tests/html/hard1b2_satellite_placement_test.zig, which asks where each kind of block
is.

**Fix**: `word: u64 align(4)`, no `reserved`: 12 bytes, 4-byte aligned, and one unaligned load on the
hosts Crane runs on. A `comptime` check in the struct fails the build at any other alignment.

**Takeaway**: **Widening a field in a header that sits in front of page bytes changes which heap range
the bytes are in. Give the wide field `align(4)` and pin the header's alignment at compile time.**
