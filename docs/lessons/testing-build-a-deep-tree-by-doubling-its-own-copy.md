# Testing: Build a deep tree by doubling its own copy, and ask it for wrong answers too

**Date**: 2026-12-22
**Lesson**: A chain that gets a copy of itself under its bottom, again and again, is 262,144 levels deep after 18 steps, in time that grows with its size alone. So every step a page can start is testable at a depth no stack survives, and what a walk answers past a number of levels shows as well as where it crashes.

**Why**: Two things hid what a deep page does to an engine. Building the page level by level costs nodes times depth, so the tests stopped at 10,000 levels, where most recursions still fit an 8 MB stack. And a crash is only half of the damage: a walk with a cap (512, 4,096 or 8,192 levels, 64 shadow trees) never crashes. It answers wrongly from there on, in silence.

**What Happened**: A probe of 120 pages, one for each thing a script can start on a tree, ran in the release build at 64, 65,536 and 262,144 levels (GitHub #796). At 65,536 levels 23 of them ended the process, among them focus(), every read of the geometry, ::selection's style, a cue's text and an option's. Four gave another answer than at 64 levels: `:dir()`, `:focus-within`, `window.length`, and an event, which never reached the document. The caps are easy to find once you look for them, as comparisons of a depth with a number, and that showed a fifth: two style sheets more than 256 elements deep had no order.

**Fix**: `deep()` in tests/html/sel667_deep_page.zig, on a thread with a main thread's 8 MB and on one with a worker's 16 MB:

```js
const top = make();
let bottom = top;
for (let depth = 1; depth < levels; depth *= 2) {
  bottom.appendChild(top.cloneNode(true));
  bottom = top.querySelector(':empty');
}
parent.appendChild(top);   // last: until here nothing has an ancestor to ask
```

Do not go down such a tree in script, one `firstChild` after another: that wraps every element of it, and a collection climbs from each wrapped one to the root. A selector finds the bottom without, and `querySelectorAll('b > b').length` counts the levels.

Run the same page at a small depth first and keep its answer: the deep run has to give the same one. Where a step's cost is the square of the depth (an element's style, an editing command), take 16,384 levels and say so in the test.

**Takeaway**: **Build deep trees by doubling a copy, detached; test every entry point at a depth no stack survives, and compare its answer with the shallow page's, because a walk with a cap does not crash - it lies.**
