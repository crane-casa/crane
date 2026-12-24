# Testing: A Bound Between Two Calls Is A Claim About Both

**Date**: 2026-12-24
**Lesson**: A test that holds one call to a share of another call's instructions fails when somebody makes the other call cheaper.
Measure the call beside itself taking the way it no longer takes.

**Why**: A count of instructions is not carried between builds or systems, so the tests compare two counts of one build. The second call
is chosen for being near by: the constructor that makes the same event, the page's own event that does the same as a click. It is
somebody else's work, and it moves.

**What Happened**: Round 35 of lane evt657 (GitHub #947) made createEvent() and initEvent() write an event where its State is. Its test
held the pair to less than 97 in a hundred of `new Event()` with the same members: 102 before, 91 after. In the joined tree of the same
batch another lane had made every constructor cheaper. The pair took what it had taken, and stood at 97.3 in one of five runs alone on
macOS. Two more tests of the lane had the same shape, one with 114 beside a bound of 119. Under ThreadSanitizer the ratios turned
round altogether: the checker's own work at each load and store stands in both counts, and not in the same share.

**Fix**: initEvent() with a type that the event has room for is counted beside initEvent() with one that is too long, which still goes the
way that both went. Nothing is made, so nothing is collected in one of the two counts, and whoever makes the call itself cheaper moves both.
Each such test skips under ThreadSanitizer, with the reason.

**Takeaway**: **Hold a call to itself: the input that takes the new way beside the one that still takes the old. Where there is none, count what
is asked - a look-up, a block, a binding entry - and not instructions. A bound that must stand beside another call needs a distance that
the other's next improvement does not close, and says what it is for.**
