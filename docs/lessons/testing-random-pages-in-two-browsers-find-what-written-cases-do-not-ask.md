# Testing: Random pages in two browsers find what written cases do not ask

**Date**: 2026-12-25
**Lesson**: Once the written cases of a layout pass, make two thousand small random pages, ask two browsers for the boxes of all of them at once, and read the shortest ones that differ. Where both browsers agree against us it is a fault; where they do not, it is a choice.

**Why**: A case that somebody writes has one property in it that somebody thought of. A layout goes wrong where two or three meet: an item with a height of its own whose contents have a percentage, in a column. Web Platform Tests are written cases too.

**What Happened**: Flex layout (GitHub #512) passed 313 pages that had been written for it, each held to Chrome's boxes, and 4,418 of the 4,813 subtests of `css/css-flexbox/`. Of the first 2,000 random pages 168 were other than in Chrome, and in 124 of those Firefox agreed with Chrome. They had some ten causes: what an item's contents take was measured with the item's own height, a least or a largest height did not count across an aspect ratio, baselines in a column, the baseline of a scroll container, `fit-content` along the line, a picture in a column that flexes. Three rounds in about two hours left 3 of 4,000, but for one cause that is not flex: the order of a line in a right-to-left block, which nobody had written down as missing.

**Fix**:
- The pages are written in the part of HTML and CSS that the tests' own reader knows (`test_page.zig`), so the same text is a page for a browser and a tree for the layout. One browser page lays out all 2,000 and answers with the boxes of every named element: a few seconds.
- A scratch test compares them, with a tolerance for the browser's 64ths of a pixel, and prints those that differ, the shortest first. Most causes are plain in the first three pages that have them.
- The second browser is asked the same. Its agreement sorts the list into faults and choices before anyone reads it.
- Each cause becomes a few written cases with its name, red first, and only then the change. The random pages stay a scratch tool: a number of them that differ is no gate.

**Takeaway**: **Written cases show that what you thought of works. Before you call a layout done, ask the browsers about pages that nobody thought of, and let their agreement tell you which answers are wrong.**
