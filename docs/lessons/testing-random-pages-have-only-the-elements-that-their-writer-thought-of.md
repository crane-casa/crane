# Testing: Random pages have only the elements that their writer thought of

**Date**: 2026-12-25
**Lesson**: Thousands of random pages that agree with two browsers say nothing about an element that the generator never writes. Before such a run is taken for proof, put every kind of element that the code tells apart once into every place, by hand.

**Why**: A generator varies what its writer knew to be a question: sizes, alignments, lines, words, boxes in boxes. A kind of box that the code treats in its own way, on a line of code that looks right, is not a question to anybody, so it is not in the generator, and the run says nothing about it. A figure such as "6 of 4,000 pages differ" hides that.

**What Happened**: The grid layout agreed with Chrome 160 and Firefox 162 on all but 6 of the 4,000 random pages of divs, texts and canvases on which the two agree themselves. By the text an item that is replaced and has a natural size keeps it, and any other fills its area; the layout had one flag for "is laid out by a size of its own", which a canvas has, and an `<input>`, a `<textarea>` and a `<select>` too. So every field in a form that is a grid was as wide as 20 letters, beside a label, where every browser has it as wide as its column: the most common use of a grid on real pages after a list of cards. Of 16,000 WPT subtests about grids one failed for it, the third of three cases of something else.

**Fix**: One page with 30 kinds of element, each in eight places (an area of a size, `justify-self: start`, `align-self: stretch`, an automatic column and so on), asked of both browsers: ten minutes. Eleven kinds differed. They are a list in the layout's tests now (`grid_test.zig`, "a field, a box to tick and any other control"), which goes through every kind that the enum has.

**Takeaway**: **Where the code asks "what kind of box is this?", make a table of all the kinds and all the places first, and ask the browsers for it. Random pages come after that, for how things act on one another.**
