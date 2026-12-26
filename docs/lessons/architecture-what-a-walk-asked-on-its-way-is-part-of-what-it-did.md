# Architecture: What a Walk Asked on Its Way Is Part of What It Did

**Date**: 2026-12-25
**Lesson**: Before a walk over everything becomes one over what has changed, list what each of its steps asked for besides. An input that is only looked at when somebody reads has nobody who reports that it moved.

**Why**: Some inputs are pushed: whoever changes them marks what they reach. Others are pulled: each reader looks at them first, as a read of a style looks at the size of the viewport, the top layer and the environment. A walk that reads every element asks for all of them without a word about it. One that goes to the marked elements finds none, and nothing says that it should have looked.

**What Happened**: `getAnimations()` read the style of every element of its tree, 25.9 M instructions among 5,000 components. It was given the document's own update instead, which goes to what is marked, for next to nothing (GitHub #1454). That update asks for a new size of the viewport only where the resize steps have found one, at the next rendering. A script that makes a frame wider and asks the frame's document for its animations comes before that, and had those of the rules for the old size. Every suite was green. The web test for it, `web-animations/interfaces/Animatable/getAnimations-iframe.html`, failed in the joined tree: the web tests of the branch's tip had not been run before it was handed in.

**Fix**: `getAnimations()` asks which rules hold, as a read of a style does, and then runs the update (dom/style/engine.zig `recalculateForAnimations`; tests/html/bst598_resized_frame_test.zig, with a rule that a media query begins and one that it ends, for a document, a shadow tree, a subtree and single elements, in a frame and in a frame of one).

**Takeaway**: **When you replace a walk, write down each input that a step of it pulled. Either it reports its changes from now on, or the new way asks for it first. And run the web tests of the area on the tip that you hand in, not on the one before.**
