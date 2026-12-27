# Performance: A pass that asks four questions of a row reads it four times

**Date**: 2026-12-22
**Lesson**: Each step of an incremental pass asks its own question of a changed row, and each question is a whole read: did it change, does its box still fit, make the box, what do its children inherit. Keep the first answer until the pass is done with the row, and give equal answers one number, so that the second row of a kind is not read at all.

**Why**: No step is slow, and none is wrong. A profile shows four callers with a quarter of the time each, and the reader they share looks as if it were the thing to make faster.

**What Happened**: Lane bst598 (GitHub #847) looked at a script that hides 1,000 rows one by one and then reads a position: 82.4 M instructions, 66.2 M in Chrome 160. Reading a style had been made faster three times already.
- A counter of style reads in a Debug build said 4 for each row. The pass now keeps the style it read until the row's box is made (`box_tree.ReadStyles`): 1.
- The 1,000 rows have one and the same style. The style engine gives the layout a number for it (`LayoutSource.styleNumber`), and the second row takes the first one's 40 values with no copy, no hash and no comparison.
- The rows were matched against the rules one by one because each has a style attribute. What the attribute declares comes after every rule, whatever the rules are, so a row takes the matches of a row of its kind and adds its own.
- The boxes that stay were looked up by their node, one table read each. They stand in the order of the nodes, so the next one is the one after the last.
- 37.0 M instructions now. With floats the same page went from 150.3 M to 85.1 M: each float was placed by a look at every float before it, and CSS 2 9.5.1 rule 5 (a float is never higher than an earlier one) makes them a line that only goes down.

**Again** (2026-12-26, GitHub #1834): each rule of a sheet that changes was asked whether it names a resource, whether it animates, whether it sets the sides of a scroll snap. A fourth question, whether an element remembers its size, was written as the third one had been, a walk of its own over the declarations and a scan of its own over the sheet's text, and nine rows of the suite cost 3 to 17 % more. None of the walks was slow. Now a table says for each property and each kind of value which of the four it can answer with yes, and one look asks them all; the next question is a bit in that table. A new question that is a copy of its neighbour is the moment to join the two.

**Fix**:
1. Count how often one pass asks for the same thing of one row, before making the asking cheaper. Put that count in a test: it does not move with the machine.
2. Keep the answer where the pass keeps its scratch, and end it with the pass.
3. Look for what the rows have in common, and for the rule of the standard that orders them. An order turns a table into "the next one", and a list that is read whole into a search.
4. Have the Debug build ask each question the long way as well and compare.

**Takeaway**: **Before a reader is made faster, count its calls for one row. The fourth answer is the first one again, and a thousand equal rows are one.**
