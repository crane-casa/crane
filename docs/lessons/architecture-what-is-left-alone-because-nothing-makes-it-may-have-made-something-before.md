# Architecture: What is left alone because nothing makes it may have made something before

**Date**: 2026-12-25
**Lesson**: A walk that passes over what has nothing now has to ask whether it had something before: that has to end.

**Why**: "No rule makes this pseudo-element, so there is nothing to do for it" is true of how it is, and is the cheap test that nearly every element passes. It says nothing of the moment in which the rule went.

**What Happened**: The update of an element's style resolves its `::before` and `::after` only where a rule can make them, which spares two resolutions for nearly every element. An animation of a pseudo-element ends where its style is resolved and does not name the animation any more. When the class of a placeholder went (`.skeleton::after { animation: shimmer 1s infinite }`), the walk passed over the pseudo-element from then on, and the animation ran for ever: sixty frames a second on a page that had long loaded, and no `animationcancel` (GitHub #1330). Where a rule for the pseudo-element is still there, as with `content: none`, `display: none` or another animation, it ended as it should. A random page found it, by comparing what the page says with what it says once every style is made anew.

**Fix**: The walk asks for both: what a rule makes now, and what something runs in from before.

```zig
try addGeneratedPseudos(allocator, &names, state); // a rule makes it
try addRunningPseudos(allocator, &names, state);   // or something runs in it, and ends
```

**Takeaway**: **Beside every "there is nothing here" that saves work, look for what was here a moment ago and who ends it.**
