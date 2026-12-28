# Architecture: A step that does more than it is for hides a rule that nobody keeps

**Date**: 2026-12-27
**Lesson**: When you take work out of a step, some other rule may have lived on that work. Find out which before you land it: the whole test directory, not the step's own tests.

**Why**: The look for pictures made the style of every element of a page, those in an element without a box too. CSS Animations 2 2.1 ends the animations below an element that comes to have no box, and Crane ends one where its element's style is made. The update of the styles goes only where a change of the document marked an element, and an effect of `display` that ends changes no document. So nobody whose task it was ended those animations. The look for pictures did, by accident, a step later in the same frame.

**What Happened**: GitHub #1975 had the look go past what has no box: 2,986 of a page's 6,635 elements. Its own tests were green. One of the 7,264 other html tests was red: the transitions below a closing popover ended one opening too late.

**Fix**: The effect says what it does. An effect whose keyframes name `display` marks its element for the next update (`style/invalidation.zig` `boxMayGo`, called where a target is told that its effect moved), and the update ends what is below it. A test asks for the update alone, with no look for pictures in it.

**Takeaway**: **Work that looks wasted may be the only thing that keeps a rule. Before you remove it, list who reads what it leaves behind, and give each rule a step of its own.**
