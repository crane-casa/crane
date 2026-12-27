# Debugging: a small page shows the fault here before it is asked of anybody else

**Date**: 2026-12-26
**Lesson**: A page that is made small by hand, from what a random round has printed, is a guess. It is the page of the fault only once it was run on the tree that has the fault, and showed it.

**Why**: The dump of a round is fifty boxes with thirty properties each. Whoever reads it sees a cause, and writes the page that would have that cause. The page then goes to three browsers, whose answers are worth reading whatever they are; so nothing says that it is another page.

**What Happened**: A round of the layout of columns ended with a page that could be scrolled without an end (GitHub #1372): in the layout made from nothing too, so a page of a few lines had to be behind it. The dump had a positioned box, a break that is asked for in it, and columns 0 px high around it. Three lists of small pages with columns of `height: 0` were asked of three browsers, rows were written from the answers and a repair was made, before one of the pages had been laid out by Crane at all. All of them were right there already, and had been before the repair.

Two prints in the code, of the round itself, said it in five minutes: the columns that had no height were not those that the box is in, but others around these. A menu that is held by a container of columns in another one was counted by neither. Of 26 pages of that shape 22 were wrong, with a scroll height that has an end; the endless one was only the worst of them. The first repair would have hidden that one, and the 21 others would be there still.

**Fix**:

1. Write the small page and lay it out on the tree with the fault, before anything else. No fault: it is another page.
2. Then ask the round, not the dump: print at the place where the wrong number is made, and read which box asks, and in what.
3. Only then ask the browsers, for the page and for its neighbours: with the thing and without, before it and behind. The number of pages that are wrong says how large the fault is.
4. Look at the repair again once the cause is known. One that takes away the number and not the reason is a guard: it may stay, with a page of its own that needs it.

**Takeaway**: **Run the small page here first. If it does not show the fault, print in the round, at the place that makes the wrong value, and ask who it is for.**
