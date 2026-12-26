# Debugging: "Nothing has changed" is asked against the beginning of the work

**Date**: 2026-12-25
**Lesson**: A pass that leaves out what is below an item which stayed the same has to come to that item before anything reads it for another one. A lazy value is made by whoever reads it first, and at its own turn it looks as if nothing had happened.

**Why**: To make one value that is worked out when it is read is to make all that it hangs on. Where the items of a list hang on one another, each turn may do a part of a later one's. The later one compares itself with what it finds, not with what was there when the work began.

**What Happened**: The update of the styles had a list: the elements that changed, in tree order, and at its end what is slotted into a slot that had been given another style (GitHub #1454). What changed inside the slotted element came before that element. To make its style was to make the slotted element's too, with the slot's new color. At its turn the slotted element had the serial that it had "before", so its children were left out: no transition ran in them, and a web font that they use from there on was not fetched. Every style was right as soon as a script read it, so no test that compares styles could see it, and the fault was three weeks old.

It came out through the random pages of another change, which ask whether a font is missing: one page in some nine hundred. Three more ways to it were found by reading the code, and by no test: a script that reads the slotted element's style before the frame, one that asks for the animations of the shadow tree, and a list of more than 4,096 elements, past which nothing that is slotted was gone to at all.

A random test was made for it that asks after each frame which displayed element has a style that is not of now. In a build with the fault it said nothing on 360 pages. Each of these pages had a rule for `::slotted()`, and that has what is slotted told of whatever its slot does. With half of the rules in each page, another half each time, 64 of 100 runs of it found the fault.

The same question found the next one on the build that was mended, on 2 of 3,000 pages (#1474), and it is the same mistake turned round. An element that has just come into the page has no style, and that is how the update knew it: "none" was the mark. A script that read the computed style of what it had put in gave it one, and the update passed it by with all that was in it. No picture there was fetched and no animation started, on any page that does what a library does before it animates something.

**Fix**:

1. Go in the order in which the values hang on one another, so that nobody is read before his turn: here down the flat tree, with a stack in place of a list that grows at its end.
2. Where a value may have been read before the pass began, whoever knows that its source is another marks it as one to go through whole. Compare nothing.
3. Where the lack of a value is what says "new", whoever fills it in outside the pass leaves another mark in its place.
4. Ask for the outcome itself, in a test: which items are not of now? (`leftBehindForTest` in src/dom/style/engine.zig walks the page and names them.) To read the values repairs them.
5. Give a random page a random part of the features, not all of them at once: one feature may answer for the lack of another. And count its finds in a build that has the fault before you trust its silence.

**Takeaway**: **A pass that skips what looks unchanged is right only if nobody looked before it. Test it by asking what it left behind: to read the values repairs them.**
