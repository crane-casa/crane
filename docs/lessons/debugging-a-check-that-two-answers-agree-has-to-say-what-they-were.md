# Debugging: A check that two answers agree has to say what the two were

**Date**: 2026-12-25
**Lesson**: A failed comparison that names neither its subject nor its two values is read as a fault of the change at hand.

**Why**: A debug build answers a style read from what the last read proved, reads again in full, and stops when the two differ. Its message was "gave another style than the full read". It did not say of which element, nor that the full read had found no style at all.

**What Happened**: The test of animations in hidden frames (GitHub #1158) stopped there. The change was about proofs of reads in frames, so two conditions of the proof were repaired, one after the other, from the reading of the code; each was right, and neither was the cause. A run that printed the subject, the frame's state and both answers took as long as either repair. It was an `<iframe>` in the page around, in no frame itself: the page had just attached a shadow root to its parent, which moved nothing that a proof is compared with (GitHub #1425), a defect of main's that no test had met.

**Fix**: The check says "of an element that is in no flat tree" where the full read finds none. Before a second repair of a failed comparison, print its subject and its two values.

**Takeaway**: **When the check that stops your test does not name what it compared, make it say so before you repair anything: the first suspect is always your own change, and a new test also walks over what was broken before.**
