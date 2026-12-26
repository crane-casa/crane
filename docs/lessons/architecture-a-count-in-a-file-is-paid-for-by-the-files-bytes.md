# Architecture: A count in a file is paid for by the file's bytes

**Date**: 2026-12-25
**Lesson**: A parser of a stranger's file may make a record for each thing that the file counts only where the file spends bytes on each. Where the width of an entry is itself in the file, it can be zero, and then a count of 65,535 is free for the file and a megabyte for the reader. And pieces that the file may lay over each other add up to more than the file is.

**Why**: "The reader checks its bounds" is true of such a file: nothing is read past the end, for nothing is read at all. The usual comfort, that memory is at most some small multiple of the file's size, rests on every entry having a size. HEIF's `iloc` box gives the widths of its own fields, 0, 4 or 8 bytes, and says for each item how many extents it has: with widths of zero an item takes 6 bytes and asks for 65,535 records of 24.

**What Happened**: GitHub #171's first AVIF reader allocated `extents[count]` before it read them, as the usual readers do. A file of 12 kilobytes asked for 3 gigabytes. The fixtures, the damaged files and 6,000 mutated ones had not shown it: no mutation of a small good file has widths of zero and a large count and many items at once. Reading the parser with one question - what does this line cost, and what did the file pay for it? - did. The same question found the second: an item's extents may all point at the same bytes, and the reader joins them, so that 65,535 extents of a whole one-megabyte file were 64 gigabytes in one block.

A second reading, after every gate had passed, found three where the price was not zero and still too low. A reference of 2 bytes made two records of 180 each, so that five megabytes of them asked for two gigabytes. As many brands as boxes, in a loop that looks through all the brands at each box, are the one times the other. And the 65,536 tiles of a grid may be one and the same piece of the file: each piece is within its bounds, and each is compared, joined and decoded.

**Fix**:
1. Append as you read, and only what has something in it: `if (len > 0) try extents.append(...)`. Skip the loop where an entry has no width, so that the time is bounded too.
2. What is joined has no more bytes than the file: count what is there, and refuse the file past that.
3. A test for each that gives the reader a fixed buffer (`std.heap.FixedBufferAllocator`) of a few megabytes and expects the file's own error, not `OutOfMemory`. The allocator of the tests would have given the 3 gigabytes.
4. Ask it of products too: a list that is looked through for each entry of another, and a piece that many records name. Ask once and keep the answer; keep numbers until it is known which of them are different things; and bound the sum over all records, not each record alone. A test counts instructions at two sizes and compares them.

**Takeaway**: **Go through a parser's allocations and loops and ask of each what the file paid for it. A width, a count or an offset that the file chooses can make the price zero.**
