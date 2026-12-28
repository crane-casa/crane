# Architecture: Walk the List of Hearers, Do Not Copy It

**Date**: 2026-12-28
**Lesson**: Whoever tells several others of something goes through their list itself. A copy into an array of a fixed number leaves out whoever comes behind it, and says nothing.

**Why**: One of those who are told may leave the list while the others are told, so the list was copied first, and an array on the stack costs nothing. Its size was a number that looked large enough on the day it was written.

**What Happened**: A lane that gave each page a process of its own found that the 65th page of a browser context heard of no change of localStorage, and the 129th of none of a cookie: each hearer was a page now, and no more one of a few renderers. One grep for the same shape found six more. A client's 65th session in one renderer heard of no navigation, and its `Page.navigate` was never answered (GitHub #2102). The 17th session on a page heard of no request. A click activated 255 frames of a page and no more, and the others kept an activation that a popup had consumed. A client got the handles of 256 tabs. On a page deeper than 64 elements the pointer left and entered 64 elements at each step, since two shortened lists of ancestors were compared from their outer ends (GitHub #2103). None of them had crashed, logged or failed a test.

**Fix**:
- Members may leave while the list is gone through: `WalkedList` (src/devtools/walked_list.zig) for one thread, `Hearers` (src/infra/hearers.zig) for several. Whoever removes a member corrects the place of whoever goes through the list.
- Nobody leaves meanwhile: go through the list itself, or ask it for the next one.
- The tree changes, and what was there before is to be told: take all of it, with an array for the usual few and the heap for more.
- An array that is filled again until nothing is left (`while (true)`, `if (count < ids.len) return`) is right as it is.

**Takeaway**: **Search for `@min(x.items.len, copy.len)` and `if (count == out.len) break`: each is somebody who is not told.**
