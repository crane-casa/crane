# Architecture: An accessor that says none for another kind of value hides the wrong question

**Date**: 2026-12-26
**Lesson**: `ComputedStyle.keyword(l)` answers `.none` for a value that is not a keyword, so asked of `display`, which has a type of its own, it always says "none": read `display().box`.

**Why**: The accessor takes any longhand and turns every value of another kind into `.none`. For most properties `.none` cannot be mistaken for an answer; for `display` it is one, and the most important.

**What Happened**: The keys of a select pass over an option that is not shown. The test for that was `style.keyword(.display) == .none`. It compiled, it read like the specification, and it was true of every option there is: no key did anything, and all the 42 rows of a new test failed the same way. The cause looked like the keys' until one option's display was printed.

**Fix**: `held.style.display().box == .none`. Before a comparison with `.none`, look at how the value is kept (src/css/values.zig `Value`): `display`, `text-transform`, `font-family`, colours and lengths are not keywords.

**Takeaway**: **A default that is also an answer lies in silence: ask a value by the accessor of its own type.**
