# Testing: A check in the middle of a batch compares what is told in two parts

**Date**: 2026-12-26
**Lesson**: A Debug check that compares an object with what it is made from is right only once everything that the change told has been read. Where one change is told in two reports, a check after the first one ends the build on a correct program. Before the check fails, ask whether the other report still waits.

**Why**: The layout hears of an element's style and of its picture apart. "Nothing of its style moved" was the true answer to the first report, and the box was made again for the second. In between, the element and its box do differ.

**What Happened**: Since #1505 an image whose picture does not come is laid out as its text, without its width and height. The check that "unchanged" is a true answer (#637) was written when nothing but an element's style decided the style that the layout is given. A page that gave such an image another class, and lost its picture before or after that, ended a Debug build (#1713). The tests of #1505 told of the picture alone, so none had the two reports in one batch. The first repair asked whether the other report was still to be read, and left out the other order: a report that is being read has its box made again with the whole level, and the level's styles are looked at first. The tests of the next change found it (#1641).

**Fix**: `Pass.verifyUnchanged` (src/platform/kit/html_layout/incremental.zig) asks, where it is about to fail and nowhere else, whether any report of this batch speaks of the element's attributes. It notes nothing: a check must not make a Debug build go another way than a release build.

**Takeaway**: **When a value begins to depend on a second source, find the checks that knew only the first one, and test both changes in one batch, in both orders.**
