# Testing: ask how large a control is in everything that can hold it

**Date**: 2026-12-26
**Lesson**: A control is as wide as its contents in some places and fills others, and which is which is said by no property of it. Tests in two or three of these places say nothing of the rest.

**Why**: The rule is one of the user agent's ("treats `auto` as fit-content") and stands in no text for most controls. So it is not missed when the control becomes an ordinary box: a block fills its container, and that looks right.

**What Happened**: A list box had been drawn as one thing, and got boxes for its options (GitHub #1403). 61 pages had its size beside Chrome's, floated, positioned, in a flex container, with every width. With `display: block` and no width there was none, and it filled the line. The first to say so was a mouse: a script pressed a row, moved 400 px to the side and let go, and the page heard of the release on a row. One page then asked for 37 places by four kinds of control (a list box, one with many choices, a drop-down box, a button), of three browsers and Crane. A list box was as a button is in every one of them, in all three browsers, and Crane missed at six, all for the same word in one condition.

**Fix**:

1. Write one page with two lists, the places (a block, a float, positioned with one inset and with both, an item of a row, of a column, of a grid, stretched and not, with a least and a largest width, a cell) and the controls, and let it put out one line for each pair.
2. Put a control beside it whose rules the engine has already. Where the browsers have the two alike everywhere, the code is one word.
3. Ask all three browsers. What they agree on is the rule, though no text says it.

**Takeaway**: **When a control becomes a box, ask its size in every kind of box that can hold it, in one page, beside a control that is right already.**
