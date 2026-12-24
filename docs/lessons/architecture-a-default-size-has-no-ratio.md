# Architecture: A default size has no ratio

**Date**: 2026-12-24
**Lesson**: A fact that is worked out from two others holds only for the kinds of thing that have it. Say for which kinds, in the one function that works it out, or every new kind gets it.

**Why**: The layout has one function for the size of every replaced box. It took "the box has a width and a height" for "the box has a ratio", which is true of a picture's natural size. A field, a select, an `<iframe>` and an `<audio>` came later, and each got its *default* size through the same two numbers. A default size is a user agent's choice and no ratio (CSS 2 10.3.2 speaks of an *intrinsic ratio*, which none of them has), so every `<input style="width: 100%">` was several lines high and every `<iframe>` with a width was half as high as it was wide (GitHub #1114).

**What Happened**: Nobody saw it for months. The tests of the controls asked for their default size, and the tests of a width asked a canvas. It came out when the sizes of the controls were compared with Chrome's over a list of styles, and a select with `width: 200px` was 74 px high (lane bugs808). The comparison was then made for 21 kinds of box and ten styles in three browsers, in one page, which took two minutes and showed that they agree on all but the `<video>`.

**Fix**: `replaced.contentSize` asks `keepsRatio(kind)`, a list whose default is no. The same function holds both sizes to their limits by the table of CSS 2 10.4 (GitHub #1115), which had been two clamps, each for itself.

**Takeaway**: **When a value is derived from the presence of others, name the kinds that have it and let every other kind have none; and test a helper with each kind that it serves in each state, not with the kind that it was written for.**
