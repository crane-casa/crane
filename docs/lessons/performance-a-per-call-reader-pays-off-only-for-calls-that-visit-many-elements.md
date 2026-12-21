# Performance: A per-call reader pays off only for calls that visit many elements

**Date**: 2026-12-21
**Lesson**: Hoisting a per-element derivation into a reader made once per call (the Browser scope, composed offsets, a table pointer) saves on every element a walk visits, and costs its setup on every call. A call that tests one element pays the setup and saves nothing. Give the reader to the walking calls only, and measure the one-element row too.

**Why**: After GitHub #672's element data became a field read (`element_data.ofNode`), each read still derived the View's Browser scope from the instance's address and loaded the two installed offsets from their hook slots: about 25 instructions an element in closest()'s walk. A `NodeReader` made once per call removed that per element.

**What Happened**: Lane sel667 ([ruling sel667-3] B3a) gave every DOM query's Matcher a NodeReader. The walking rows dropped: closest-miss 3,655 to 3,248, querySelectorAll on a descendant selector 1,907k to 1,641k (two-point, linux-1). The one-element rows rose: matches('*') 1,351 to 1,380 and the matches rows by 20-30, because matches() tests a single element and now paid for the scope lookup and the reader. matches() then made no reader and read through `ofNode`, and only closest() and the querySelector family kept theirs.

**Fix**:
1. Make the reader in the calls that walk (closest, querySelector, querySelectorAll, a style resolution's candidate loop), never in a call that tests one element.
2. Keep each element's Debug cross-check on the reader's reads, including that the element is of the reader's Browser.
3. Measure a one-element twin (matches('*'), closest('*')) beside the walking rows: a per-call cost shows only there.

**Takeaway**: **A per-call reader saves per element and costs per call: give it to the calls that walk, and watch the one-element row for its setup.**
