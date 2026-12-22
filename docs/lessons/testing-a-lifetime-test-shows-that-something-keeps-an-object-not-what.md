# Testing: A lifetime test shows that something keeps an object, not what

**Date**: 2026-12-22
**Lesson**: A test that asserts an object is still alive passes whichever thing keeps it. If its comment names the keeper, take that keeper out once and see the test fail, or the comment is a guess.

**Why**: "Still alive after a collection" is one bit. It says that at least one of all the holds, edges and roots around the object worked. The one the author had in mind may not even exist in the fixture.

**What Happened**: A test of a MutationObserver with a record waiting said that "the agent's pending mutation observers" keep it, and had passed for months. Its fixture's agent has no host, and only a host has that set. What kept the observer there was a set of strong holds on the records' targets, inside the observer's own queue: target, its registered observer list, the observer. When that second set went (GitHub #662), because on a page the agent's set does the work, the test failed, and it looked at first as if the change let go of an observer a page still needed. The page test, where the named keeper exists, passed: the record was delivered after young churn and two full collections.

**Fix**: The claim stays where its keeper exists (`tests/html/worlds2_unreferenced_observers_test.zig`). The fixture's test says what its fixture can show: with no agent waiting to notify it, the observer, its waiting record and the record's target hold only one another, and go together once script names none of them (`tests/v8/worlds2_observer_young_collections_test.zig`).

**Takeaway**: **Name the keeper in the test, then remove it once and watch the test fail. A lifetime test that passes without its keeper is testing something else.**
