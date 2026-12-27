# Testing: A control has to hold the change that its fault needs

**Date**: 2026-12-27
**Lesson**: A random search proves nothing by finding nothing, until it has found a known fault that was put back; and it finds that one only if it draws the change that the fault needs.

**Why**: Random changes of a page are drawn from a list that somebody wrote. A fault that needs two values of one element to change in one step is not met by a list whose every entry changes one, however long it runs.

**What Happened**: Saved pages were changed at random in a build that compares each layout with one of the whole page. As a control the repair of GitHub #1837 was taken out: a box whose transform changes together with a value that is the same to the layout. 8 pages with 800 changes each did not find it. The list had a change of a transform and another value, but at a random element, which seldom had a transform before; and no box to scroll around it. With an entry of its own (a moved box in one that scrolls, moved elsewhere together with a value such as `list-style`) 5 of 8 seeds found it within 420 changes, and the build with the repair passed the same places.

**Fix**:

1. Take a repair of the last days out, and let the search run on that build.
2. If it finds nothing, read the smallest page of that fault, and give the list an entry that makes it, at elements that it keeps for that.
3. Run the same seeds on the build with the repair: they have to go past the place where the control ended.
4. Only then does a clean run on the new tree say something, and only about faults of the kinds that the list has.

**Takeaway**: **Before you trust a search that found nothing, put a known fault back and see it found. If it is not, the list of changes is wrong, not the time too short.**
