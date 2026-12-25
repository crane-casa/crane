# Architecture: A null for two reasons merges into a fault

**Date**: 2026-12-24
**Lesson**: A function that answers null for "there is nothing to do" is asked by its callers why. Give each reason an answer of its own before another branch adds a second one.

**Why**: Two branches that change one function each read null as their own reason. Their texts merge, or meet in a conflict that looks like one line against another, and the result compiles. No test of either branch fails, because each has the callers that fit its reason.

**What Happened**: `Moving.begin` answered null where nobody had to hear that a hover, a press or the focus went from one element to another. One branch (GitHub #1090) made it the one place that such a move goes through, and null came to mean "no rule asks for this state": the caller then took the move out of what an update is due for. The other (GitHub #1020) answered null as well where the rules for the state only paint, so that the layout is not told of a colour. Merged by their texts, a hover with a transition on a colour was a move that no rule asks for, and the page had no update to start the transition in. Reading the conflict did not show it; reading the callers of the merged function did.

**Fix**: A test hovers over an element with a transition on its colour in a page that was laid out (tests/html/str652_click_frame_test.zig). "No rule asks for the state" stayed null. "The rules move no box" is a question of its own, asked by the one caller that tells the layout (src/dom/style/invalidation.zig `StateReads.movesBoxes`).

**Takeaway**: **After a merge in which both sides changed one function, read its callers and not only the conflict; and when null gets a second reason, it is time for a second name.**
