# Testing: The Second Call Takes Another Way Than the First: Look at Both

**Date**: 2026-12-26
**Lesson**: The adapter answers the first call of a constructor by the long way and learns from it, and the next ones by a short one, and either does something more when it is the first since a collection. A proof about one of these says nothing about the others, and a test that goes from call to call may change from one to the other unseen.

**Why**: A call has more than one way: the generic callback, the one that is answered from the call's own words once the constructor is known, and in both a step that is due once after each collection (young_objects.zig `Names.arm`). Which one it takes depends on what came before it.

**What Happened**: Reading said that five constructors of observers keep the page's callback in a hold before the observer has a wrapper that the collector finds it through (#1652). A test then made a full collection at every place of each constructor, one place a round, found nothing lost, and the reading was withdrawn as disproved. But the first round was the constructor's first call, which went the long way, and the second one took the short way, which has one place: that round asked for the second place, met none, and the test ended as if it had seen them all. The web tests with collections at random places lost a callback in one round of a thousand, and always the second observer's of four (`1011`): where the collection moved the map that the constructor is known by, the first one goes the long way again, and the second is the first young object since, for which the adapter makes an object of its own (#1671).

**Fix**:
1. Give every such test a table of what comes before each call: nothing, a full collection and one call, two calls and a young collection. tests/v8/bst598_lost_callback_test.zig `befores` is one. The same before each round, so that every round takes the same way.
2. When a random run fails and the exact test does not, print which one of several equal calls failed. `1011` in every case said more than the count of the failures.
3. A reading that a measurement disproves is not wrong yet. Ask first what the measurement cannot see.

**Takeaway**: **"No place of this call loses it" holds for the way that the call took. List the ways, and put each of them behind the test.**
