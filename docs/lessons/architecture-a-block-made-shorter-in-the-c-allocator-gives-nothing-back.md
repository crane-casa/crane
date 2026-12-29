# Architecture: A block made shorter in the C allocator gives nothing back

**Date**: 2026-12-29
**Lesson**: `std.heap.c_allocator` answers yes to every request to make a block shorter, and keeps all of the block.

**Why**: Its `resize` returns true for any length up to the one the block has ("in-place shrink always works"), without a word to the C library. `Allocator.realloc` asks that first, so it never comes to a new, smaller block. The slice says 64 KB, and `malloc` has 54 MB for it until `free`. The testing allocator and Crane's own heap do give memory back, or move the block, so no test sees the difference.

**What Happened** (GitHub #2273): each end of the channel between the browser's process and a page's read into a buffer that grew to the longest message, and made it 64 KB again with `realloc` when that message was done. The code read as if the memory had gone. The browser held 20.9 MB for good after a page had answered 10 MB of text, and 54.7 MB after a snapshot of 20,000 paragraphs. `perf_bench` showed it, on one release program in both of its forms; no test had.

**Fix**:
1. Take a new block of the usual length, and free the long one.
2. Test it with an allocator that does as the C allocator does: it says yes to a shorter length, and counts what it was asked for until the `free` (`AsMalloc` in src/ipc/channel.zig).

**Takeaway**: **A buffer that is to be small again needs another block. `realloc` to less is a promise that only some allocators keep, and the one that ships is not among them.**
