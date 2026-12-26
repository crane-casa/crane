# Testing: A collection at each allocation of a call finds what rounds by the thousand meet by chance

**Date**: 2026-12-26
**Lesson**: Leave V8's young generation exactly as many bytes as the call is to use before a collection, go through the numbers by eight, and ask each answer for its value. Every allocation of the call has had its collection within a second, and a handle that kept nothing has been read empty once.

**Why**: A borrowed wrapper is lost only when a collection begins between the handle and its reading (docs/lessons/architecture-a-borrowed-wrapper-is-droppable-read-it-before-the-next-allocation.md). That is 20 or 30 bytes out of the young generation's million, so a call meets it about once in 40,000 times. A test that calls a member twice never does, and one that calls it in a loop does when the loop is long and its garbage is of the right kind.

**What Happened**: `getComputedStyle(element)` in an isolated world makes the element's wrapper for the page, and then the object that is to hold it. The second allocation could collect the first (GitHub #1632). The rule against that was four weeks old when the code was written, its inventory was complete for its day, and the code's own tests in isolated worlds asked whose element the object was, after calls in which no collection came. Three of 86 loads of recorded pages ended there, under a client's script that reads computed styles by the thousand.

With the helper below the first run of the test ended the process at the same place. Then 512 calls went through it, 220 kinds of them in the page's world and in an isolated one: a DOM's reads, lists, events, observers, streams, style sheets, what an event carries from one world to another. 11,000 collections came inside them, and they found one more: a world's first read of `sheet.cssRules`, whose list the collector took between the page's wrapper of it and the world's.

**Fix**:
1. `ffi.v8_test_Isolate_LeaveYoung(isolate, room)` empties the young generation, and fills it with Strings until V8's own count says that `room` bytes are left (`HeapSpaceStatistics::space_available_size` of `new_space`, right to the word).
2. tests/v8/every_allocation.zig gives a realm `everyAllocation({ make, call, right, least })`: the call with 0 bytes left, 8, 16, until none comes in it any more. It says how many came, so a test that never had the window fails and does not pass.
3. Ask for the value. A wrapper that is gone is the end of the process in one place, `undefined` in another, and a new object in a third.
4. A number costs a millisecond, so ask it of every member that a change touches, in the page's world and in an isolated one, before the code is reviewed.

**Takeaway**: **When a call hands V8 a handle that keeps nothing, do not loop until a collection falls into the gap: count out the bytes, and have one at every allocation.**
