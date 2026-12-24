# Architecture: An answer that needs the same answer of what is inside doubles with each level

**Date**: 2026-12-24
**Lesson**: A read that walks what is in an element, and on the way asks each thing in it for a value that takes such a walk itself, walks the innermost once for each level around it, times two at each: 2^n for n levels. It recurses as deep as the page nests, too. Find the innermost first, from a list, and keep each for the length of the read.

**Why**: The two parts look harmless apart. "The box of a group is around what is in it, where each thing's transform puts it" is one walk. "`transform-box: fill-box` turns an element around its own box" is one more walk, for an element that says so. But where such an element is inside another one, the outer box needs the inner transform, which needs the inner box, and then the outer walk goes over the same things again with the transform that it has now. Nothing in either function shows it, and no page that a person writes nests more than two.

**What Happened**: The first version of the drawings' geometry (#1096) had it: `bounds()` asked `own()` for each child's matrix, `own()` asked `referenceBox()`, and that asked `bounds()`. The tests, some 170 drawings with the answers of three browsers, all passed. It was found by reading, in the hour in which the machines were busy: 64 groups with `transform-box: fill-box` would have taken 2^64 steps. And a cycle was behind it: a stroke that does not scale asks for the whole matrix to the page, through the very transform whose box was being found, which would have overflowed the stack for a page of two elements. Browsers do not meet either, because layout keeps each box as it goes up.

**Fix**: `Drawing.referenceBox()` lists the element and all that is in it that turns around a box of its own, outermost first, takes them from the end of the list, and keeps each box in the `Drawing`, which lasts for one read. What is found inside such a search does not ask for what it is for: a stroke that does not scale counts as one that does. A test nests 64 of them.

**Takeaway**: **When f(outer) calls g(inner) and g(inner) calls f(inner), count the calls for ten levels before you trust the tests. A read has no layout behind it that has kept the parts: it keeps them itself, for as long as it lasts, and it goes through a list and not through itself.**
