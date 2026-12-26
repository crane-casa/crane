# Workflow: List every way in before you narrow a question

**Date**: 2026-12-25
**Lesson**: Before a check is made narrower, write down every way in which the thing it looks for can come in, make a page for each, and ask the browsers. The list is the proof that the narrow check misses nothing, and it finds the ways that the wide one missed.

**Why**: A wide check hides its gaps: it says yes so often that nobody sees where it should say yes and does not. A narrow one depends on the list of ways being complete, and that list is not in the code: each place that brings a value was written by itself, and asks the check, or does not, by itself.

**What Happened**: Whether a page's styles have to be made for its images was asked of its texts, and any `var()` counted, because it may bring an address (GitHub #1418). Nearly every page has one, for colours and lengths. What a `var()` stands for is written somewhere, so only the text with the address in it has to count. To be sure, 25 pages were made, one for each place where such a text can be: a sheet, a style attribute, the fallback of a `var()`, `insertRule()`, an adopted sheet, `@property`, `registerProperty()`, `@function`, a keyframe, a shadow tree. Chrome loads the image in 22 of them. Crane never asked for it in seven, with the wide check: of a sheet that a script had made, the custom properties, the fallbacks, `@property` and `@function` were asked by nobody (GitHub #1445), and nothing but a page that has nothing else in it could show that.

**Fix**: One function says of a declaration whether it names a resource, for a rule and for a style attribute alike (`resource_loading.blockNamesResource`), and the pages are a test (tests/devtools/cmds1_load_waits_test.zig, `named`).

**Takeaway**: **List the ways in, make a page of each, and try them in a browser before the check becomes narrower. What the list finds is worth more than what the check saves.**
