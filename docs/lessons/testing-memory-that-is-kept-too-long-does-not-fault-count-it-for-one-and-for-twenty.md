# Testing: Memory that is kept too long does not fault - count it for one and for twenty

**Date**: 2026-12-26
**Lesson**: An allocator that faults on a read after a free says nothing of what is kept too long, nor of a stale name that nobody reads through. Count the live blocks after one and after twenty of the same thing, and look at the difference.

**Why**: One fault in the code has two halves. A record is freed while something still names it: that faults only if somebody reads through the name. And what names it stays allocated: that never faults, and where it goes with its connection in the end, no leak check at the end sees it either.

**What Happened**: curl told a connection's HTTP/2 filter that a transfer was over before it sent off the rest of its request, and the filter took the transfer in once more (GitHub #1590, curl's 8b0744af5b1b). The tests run on curl memory whose blocks have pages of their own and lose them at the free (tests/fetch/curl_memory.zig). Five of the six plain tests passed with the old curl: the server never answered the stream that was left, so nobody read the freed record. The sixth counted curl's small blocks while the connection was open: 117 after one refused upload, 118 after two, 124 after five, 134 after ten, 154 after twenty. Two for each upload, one of 288 bytes and one of 24.

The first form of that test asked for equal numbers, and failed with the repair in: 115 after one upload, 114 after twenty. I took the odd block for something in flight, and wrote so before I had looked. A list of the blocks by length said otherwise in one run: it is a block of 10 bytes that is there for one upload and not for two or more, every time.

**Fix**: Ask for less than one block more for each one more, and print both numbers when the test fails:

```zig
if (twenty >= one + (most - 1)) {
    std.debug.print("curl's small blocks with the connection open: {d} after one refused upload, {d} after {d}\n", .{ one, twenty, most });
    return error.ConnectionKeepsUploads;
}
```

The limit is 134 with the repair and 136 without it, and the counts are 114 and 154: it stands in the middle, not beside either. To find what is kept, list the live blocks by length for one and for twenty.

**Takeaway**: **A clean run over memory that faults on a stale read does not say that nothing stale is kept. Count what is there after one and after twenty, let the limit stand in the middle between the two outcomes, and read the lengths before you name a cause.**
