# Testing: A comparison that reads through the wrong door tests the other path twice

**Date**: 2026-12-22
**Lesson**: A test that compares a fast path with the general one must count that the fast path ran: what the test itself does to read the result can switch it off.

**Why**: The fast path asks whether anybody would be told of the change. A test is somebody: the objects it reads the result through may be the ones that are told.

**What Happened**: A test set every writable property of every HTML element to 21 values in two documents, one with the direct setters and one without, and compared what each element said after each write. It read the attributes with `[...element.attributes]`. That makes an Attr node for each, an element whose Attr nodes script was given is told of every later change of them, and so all writes but the first few went the general way in both documents. The two agreed, 8,000 lines of them. The test had one more assertion, that at least 4,000 writes were direct, and that one said 159.

**Fix**: Read with `getAttributeNames()` and `getAttribute()`, which make nothing. The same assertion then said more than 4,000, and only then did the agreement mean anything.

**Takeaway**: **Beside "the two agree", assert how often the path under test was taken. And read the result by the way that leaves the least behind: no node wrapper, no Attr node, no live collection that the path has to keep in step.**
