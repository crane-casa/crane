# Testing: Put a fault back, and count how many random pages find it

**Date**: 2026-12-27
**Lesson**: Random inputs with everything in them hide faults from one another. How much a passing random test says is measured by a fault that is known to be there.

**Why**: A generator is written to have each feature in it, so each input has most of them. Where the result is "enough was done again", the widest feature of an input does the work of all others, and what a narrow one forgets is never seen.

**What Happened**: 330 random pages with `:has()` rules of each shape passed for a new invalidation (GitHub #1929). A development build with a fault put back, one that a small existing test had caught, passed 240 such pages as well: each had some rule for `*` or `:first-child`, which restyled whatever the fault left out. With one or two rules in most pages, each for elements with a name, and thousands of pages in a release build instead of hundreds in a development one, two pages in 12,000 came out wrong, by an old fault that nobody had known.

**Fix**: The page that compares itself runs without a test harness, in any build: a release build does a thousand in half a minute. The generator has a parameter for how much is in a page, and most pages have little.

**Takeaway**: **Before you count passing random inputs as proof, put a fault back and see how many of them find it. Then make the inputs smaller and more of them.**
