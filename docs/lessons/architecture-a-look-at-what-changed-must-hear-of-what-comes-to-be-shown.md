# Architecture: A look at what changed must hear of what comes to be shown

**Date**: 2026-12-26
**Lesson**: Where a pass over everything becomes a pass over what a change said something of, a thing that is only shown or hidden says nothing by itself. List the ways in which that happens, and ask about each on a page of its own.

**Why**: The styles and the texts of what is in an object, a popover or a details are the same before and after. "Its style is another" and "its text is another" are therefore not all the reasons to look at an element again; "it is shown now" is one, and each algorithm that shows something has to say it.

**What Happened**: Each frame looked at every element for the pictures and web fonts in use. Since #1332 it looks only at the elements that were touched. An object that gave up its picture touched nothing, so the font of the text it then showed was never asked for (#1717). The Debug check that looks at every element afterwards ended 7 of 120 runs of one page, always as the browser was closing, so it looked like a matter of the browser's end. It was the same change: the end of the object's request. A release build with that page showed the font "unloaded" for good. Then fourteen ways of showing something were asked about in one document, and all seemed right, because the first look at everything found what the others were waiting for. In a document of its own each, a popover was wrong too, and had been since 0.1.0 (#1718).

**Fix**: `resource_loading.contentsShown(element)` where what is in an element is shown from now on, and `resource_loading.stale(document)` where the styles may be others and nobody knows whose. tests/html/bst598_shown_later_test.zig goes through the ways, each on its own page.

**Takeaway**: **A check that fails only at an odd moment has found an ordinary change there. Look for the same change in ordinary use before you call it a matter of that moment; and test each trigger alone, since one of them hides the rest.**
