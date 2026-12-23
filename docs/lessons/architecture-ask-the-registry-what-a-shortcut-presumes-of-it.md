# Architecture: Ask the registry what a shortcut presumes of it

**Date**: 2026-12-22
**Lesson**: "Every step that is registered today is for a connected element" is a fact about a list, so the list answers it: one mask, computed where a step is registered. Written as a comment beside a shortcut it is true until the next registration.

**Why**: A registry exists so that the code that walks it does not know who is in it. A shortcut round the walk brings that knowledge back, in a place nobody who registers a step will read.

**What Happened**: Lane ins653 (GitHub #653): when a DocumentFragment's children go to their new parent, "remove" runs the removing steps of each, for a tree that is in no document. The direct insertion asked each node's own kind and left the generic steps out, "for the generic ones are for a connected element". All five are. A Debug audit asked the list as well and compared; it was silent in ten thousand tests, until one that registers a step of its own, for any node, moved a fragment and stopped there. The step would have been skipped without a word in a release build.

**Fix**: The list of a step kind keeps the steps whose filter does not name "connected", as it keeps the ones that tell somebody: computed when a step is added, one load to ask. The shortcut asks it once, and gives the change to the generic algorithm where there is one. The audit stays.

**Takeaway**: **When a shortcut is right because of what a registry holds, make the registry say so: a word it keeps itself is as cheap as the assumption, and it cannot go stale.**
