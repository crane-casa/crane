# Testing: A Page On Which Something Else Changes Hides That Nobody Asks

**Date**: 2026-12-25
**Lesson**: Work that is done in the wake of another trigger looks right wherever that trigger comes too: test it on a page on which nothing else happens, and count what it does on a page on which it has nothing to do.

**Why**: The selection of a page's images ran when something had changed. It had a step of its own for animations, for "what an animation puts on its target is another at each frame". The step ran in a selection, and an animation's progress asked for none. So it did its work where a class or a style changed in the same frame, and did not exist where the animation was all that moved.

**What Happened**: No image that only `@keyframes`, a transition or `animate()` names was ever fetched, on 27 of 29 small pages beside Chrome (GitHub #1327), while the step was there and was even expensive: on one page a script wrote a class in each frame, and the step resolved the styles of 226 elements that turned and faded without end, 78 % of the frame, to find that none of them had an image (#1322). The same line of code was too much on one page and nothing at all on the other, and each fault hid the other: the cost made it look at work.

**Fix**: What moves says so itself: an animation that can bring an image touches its element, whatever else happens, and one that cannot is left out (dom.style animated_resources.zig). The tests have a page with one animation and no other change, for each property; and a count of the styles that are read beside two hundred animations that can bring nothing.

**Takeaway**: **For work that hangs on a trigger, write two tests: the trigger alone, with nothing else on the page, and the work's price where it has nothing to find.** A test page that also changes a class proves neither.
