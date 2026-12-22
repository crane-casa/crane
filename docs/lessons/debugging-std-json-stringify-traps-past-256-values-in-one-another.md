# Debugging: std.json.Stringify traps past 256 values in one another

**Date**: 2026-12-22
**Lesson**: In a build with safety checks - Crane's releases are such builds - `std.json.Stringify` keeps a bit for each value it is inside, in a buffer of 256 of them, and panics at the next. Give it nothing whose nesting a page decides.

**Why**: The bits are there to check that `beginArray` is ended by `endArray` and not by `endObject`. Their number is a private constant (`safety_checks_hint`, `.checked_to_fixed_depth = 256`), the write past it is `index out of bounds: index 32, len 32` in `BitStack.pushWithStateAssumeCapacity`, and in a ReleaseFast build there is no buffer and no trap, so std's own tests and examples never meet it. A tree written as an object with a `children` array is two values a level: 128 levels of it are the end.

**What Happened**: A test of a page 32,768 elements deep asked DevTools for its document. The answer nests 520 nodes, by design, and the process of the Debug build ended (GitHub #796). The release answered it: its writer is our own (`json_rpc.Compiled`), and the Debug build writes each answer with std's writer too, to compare. A search for the other callers found two where the page's nesting reaches std's writer in the release: the MCP server's structured snapshot and a page tool's result, where 130 focusable elements in one another end the whole server (GitHub #841).

**Fix**: Where a page decides the nesting, write with `json_rpc.Compiled`, or build a copy without going through text, and bound the depth in words of your own: both sides call themselves once a level. Where std's writer is a reference to compare with, leave out what it cannot write (`Compiled.stringifies`). `std.json`'s parser is no danger here: it keeps its nesting on the heap.

**Takeaway**: **Before a tree or a value of the page's goes into `std.json.Stringify`, ask how deep it can nest: two JSON values a level, and the 257th ends the process.**
