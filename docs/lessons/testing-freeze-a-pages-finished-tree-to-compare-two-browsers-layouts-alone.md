# Testing: Freeze a page's finished tree to compare two browsers' layouts alone

**Date**: 2026-12-25
**Lesson**: To see where a layout differs from another browser's on real pages, take the tree that the page's scripts made in one browser, write it out as a page without scripts, and lay that same page out in both.

**Why**: Two loads of a recorded page differ before anything is laid out: an experiment picks another variant, a script measures and writes a height, a picture comes in the format that this browser asked for. Each moves every box below it, and the first box that is wrong is one of thousands.

**What Happened**: 43 recorded pages were compared box by box (GitHub #512, #1505). Live, the pictures alone hid the rest: the recording had them in the formats that Chrome had asked for. Frozen, nine of the pages had 98 of 100 boxes within 4 px at the first try, and the others said by themselves
what was missing. The first differences, sorted by the kind of box, gave a list in an hour: text in web fonts, grids, an alternative text that had no box, fields that were 6 px too narrow, a media query with `calc(1rem * 2)` that never matched and moved half of a page (GitHub #1516), a ratio that was
taken of the wrong box. None of these had been seen by the web tests, and most were repaired the same day. With ten causes named, each was taken out of the pages in both browsers: alone, to see what it weighs, and then all together. 93 of 100 boxes agreed then, where 76 had, so that nothing large was
missing from the list.

**Fix**: Serialize the tree after the page has settled. What a tree written as HTML loses has to be put back: the rules that a script inserted (`sheet.cssRules`, not the text of the `style` element), adopted style sheets, open shadow trees (`<template shadowrootmode>`), the value of a field. What
is no layout has to go: scripts, `srcset` (each picture becomes an empty one of its natural size), animations and transitions, contents of frames, the room that one browser keeps for a scroll bar. Serve it at the page's own address, so that style sheets and fonts are found. Do it twice, with web
fonts and with `Content-Security-Policy: font-src 'none'`: the difference is what the fonts cost. Then list the boxes whose size is another one while their children's are not, and those that moved while what is before them did not: a page has a dozen of these, not thousands.

To weigh a cause, take the feature out of the page in both browsers (`* { text-box: normal !important }`, or a letter of one script for that of another) and count the boxes that agree again. To see whether the list is complete, take out all of them at once.

**Takeaway**: **Compare what you are repairing: one tree, two layouts. A comparison of live pages is one of scripts, networks and formats too, and the first of these to differ hides the others.**
