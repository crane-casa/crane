# Architecture: A predicate that asks one more question has twins that do not

**Date**: 2026-12-25
**Lesson**: When a test of an element's state learns to ask something new, find who answers the same question the cheap way, and who decides from other signs when it is asked at all.

**Why**: A state that is dear to compute has more than one reader: the full test, a cheap one that says "known, with nothing resolved", and a trigger that says "nothing moved, so nobody need ask". The three agree only as long as they stand on the same inputs. A change to the full test compiles and passes its own tests, and makes the others wrong without a word.

**What Happened**: An element in a frame that is not shown stopped being a focusable area (GitHub #787): `isRenderedForFocus` asked the frames around the document from then on. `isKnownRenderedForFocus`, its twin for the look at the end of a task, still said yes at the document's root. And the look asked its twin only when a style *of that document* had moved, where now a style of the document around it decides. So the look said that an update of the rendering had nothing to do, and the update took the focus away all the same. A Debug build checks one against the other and stopped, in two web tests of 21,973, each time. The commit had passed its own tests, which hide a frame that nobody has the focus in.

**Fix**: `dom.style.engine.isKnownShown` asks the containers of the frames by the styles that are known, and `focus.fixupWaitsForBoxes` asks what no style of the document says: the frames around it, and whether the box of a scroll container is to be made again (GitHub #1278, which had widened the same test the day before).

**Takeaway**: **Before you add a question to a predicate, grep for the words of its name: `isKnown...`, `...Waits`, `...May...`, a cached bit, a Debug check that compares. Each of them stands on the inputs of yesterday. And ask of the trigger in front of them: does it move when the new input moves?**
