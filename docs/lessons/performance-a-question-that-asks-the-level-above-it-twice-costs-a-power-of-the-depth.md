# Performance: A question that asks the level above it twice costs a power of the depth

**Date**: 2026-12-25
**Lesson**: Where the answer for a thing needs the answer for what it is in - a frame and the frame around it, a box and its containing block -, count how often one level asks the next. Two is not a factor of two: it is one for every level.

**Why**: Nothing on the way looks wrong. Each step asks for what it needs, through a function whose one call is cheap, and whoever measures it does so on a page with one frame. A change that adds a second question to a level doubles nothing that a benchmark shows, and a page with a dozen levels stands still.

**What Happened**: How large the window of a frame is, is how large its container's box is. For the box the document around it has its styles and its layout made, whose revision reads the width and the height of its own window: two questions a level, since 2026, and a dozen frames in one another took 8 ms. With GitHub #787 a frame also asks whether the one around it has a box, and its container was asked four things in place of one: four and more questions a level, 125 readings of a container at three levels of hidden frames in a Debug build, two seconds at eleven in a release. All tests were green. A recorded page whose advertisers nest hidden frames never came up (GitHub #1373).

**Fix**:
1. Make the outermost question the owner of a list of answers, and have each level answer once into it (`dom.frame_reads`). The list ends with the question, so no change of a level has to be told to anybody. That is safe where nothing runs in between that could change an answer: no script, no node that moves.
2. Do not keep the answers past the question to save more: then every change that they depend on has to end them, and the one that is forgotten is a wrong size.
3. Pin it by a count at two depths, not by a time: at twelve levels each is asked as often as at three. The count goes where the question is asked, so that the test sees whoever asks.

**Takeaway**: **When you add a question to something that asks its parent, count what one level asks of the next, and write the test at twelve levels.**
