# Architecture: A number that all share says that something moved, not that yours did

**Date**: 2026-12-26
**Lesson**: A counter that every change of a kind moves is a fine question for "is there anything to look at?" and a wrong key for "is mine another one?". Look when it moved, compare what is yours, and tell whoever stands on you only of that.

**Why**: One revision for the values of all animations of a tab was the style key of every animated element, and the reason to tell its page's layout. It costs nothing to keep and is never wrong in one direction: nothing goes unseen. In the other it is wrong each time anything else moves. An animation that is over has the same value for good, and its element's style was made again, and its page laid out, in each frame of any other animation, one in a hidden frame of an advertisement among them.

**What Happened**: GitHub #1598, what was left of #416. nytimes.com, open and at rest, worked for 90 ms in each second: a picture had faded in, and a payment button's hidden frame turned. 22 pages that I made to look like it had nothing of the kind, because all of them had one ingredient of the two. The page itself said which: with a script I took the elements away one after the other while the counter of layouts still ran, and what was left was one finished animation and one frame.

**Fix**:

1. Keep the shared revision as the question whether to look (`Registry.values_revision`).
2. When it moved, compare for each element what its values are made from: which effects, what each was given, where it is in its iteration (`effect_stack.madeFrom`). Its key moves only when that did, and only then is the layout told.
3. Let time move only what goes on: a frame that finds an animation where it was is no change (`Animation.timeMoved`).
4. Then ask who lived on the noise. A page that comes out of the back/forward cache has its animations' time again, and nothing said so: its first frame had always moved the number, and made it good (GitHub #1611, wrong in `popstate` and `pageshow` all along). With a quiet number it would have been wrong for good, and no test of the change itself could see it. The number was asked one question, "for what reasons can the answer be another one?", and each reason without a voice got one.

**Takeaway**: **When a page at rest works, do not build pages that look like it. Take the real one apart while its counter still runs.** Two ingredients that are harmless alone are found in minutes that way, and seldom by guessing. And **when you make a signal say less, list whoever heard of its own change only because the signal said too much.**
