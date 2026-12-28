# Architecture: A walk that is too wide may be what something else lives by

**Date**: 2026-12-27
**Lesson**: Before a walk is made narrower, list what happens as a side effect of what it does to each thing it passes, and find who else sees to that.

**Why**: A walk that makes a style, takes a lock or fills a cache does more than its name says. As long as it goes everywhere, whatever hangs on that side effect works, and no test of its own fails when nobody does it on purpose.

**What Happened**: The look for images and fonts went below elements with `display: none` and made styles there that nobody asked for, a third of all styles on a news page (GitHub #1928). It passes those by now. One test of another area failed: a dialog that fades out by a transition of its `display`. To make the style of an element that is shown no more is also what ends the transitions in it. An update of the styles does that on purpose (`UpdateWalk.hideBelow`), but no update comes for the time of an animation, and so it had always been the look for images that ended them.

**Fix**: The look at the effects says it by name now: an element that an effect moves and that is not displayed has what runs below it ended (`engine.endBelowHidden`).

**Takeaway**: **When you make a walk narrower, run every suite and not the ones of its area: what relied on it does not know that it did.**
