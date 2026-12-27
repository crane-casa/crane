# Testing: A Walk Over the Places of a Call Starts With a Call That Was Made Before

**Date**: 2026-12-26
**Lesson**: A test that goes through the places of a call, by making the call again and again with a collection at the next place, asks another call each time while the first ones go other ways than all the later ones. Make those first, and let the walk begin behind them.

**Why**: The first object of an interface has its interface object made on the way, and is wrapped by the generic steps. The second teaches the short way. From the third on every one is alike. `everyPlace` (tests/v8/every_allocation.zig) ends with the first call that has fewer places than it was asked for. So it had a collection at the first place of the first call, found that the second had no second place, and said "ok, one place". No collection had ever come at the one place that the later calls have.

**What Happened**: Five observers lost their callback to a collection that comes while their object gets its anchor, in a page that has an isolated world (GitHub #1777). A test of those five was red before the repair and green behind it. Then a test asked fifty-one kinds of object the same, and passed. Run on the tree before the repair it was red too, and looked right for that: it named six kinds. The five that the bug was about were not among them. They had passed, in a build that loses their callback every time.

**Fix**:
1. Two of each kind are made before its walk, and a whole collection comes before each call that is asked, so that none takes what a dead one has left.
2. The walk says how many places it must find at the least, one for each kind whose making has to ask V8 for memory.
3. The red run then named eleven kinds, the five among them.

**Takeaway**: **Look for the case that you started from among those that a new test names on the tree before the repair. A test that is red for others is not a test of yours yet.**
