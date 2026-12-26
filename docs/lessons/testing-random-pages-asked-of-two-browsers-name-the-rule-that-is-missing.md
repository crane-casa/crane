# Testing: Random pages asked of two browsers name the rule that is missing

**Date**: 2026-12-25
**Lesson**: Let a seed write the page, ask Chrome and Firefox for every box once, and count three things: how often Crane has Chrome's boxes, how often Firefox's, and how often it has neither while the two agree. The third number is brought to 0 first.

**Why**: A row that you write yourself tests a rule that you know. CSS Tables 3 leaves most of how wide a column is to a "TODO", and the two browsers have dozens of rules there that no text says. A random page meets them in every combination, and a page on which two browsers agree is one on which there is a right answer.

**What Happened**: Tables (GitHub #512) had 160 rows written by hand, all as in Chrome, and of 300 random ones with nothing but words and widths in them one was. The pages came in levels - widths; then heights; spans; collapsed borders, fixed tables and hidden rows - so that a difference named the
rule that it was about: at the first level alone percentages of a column's width, `max-width` on a cell and what a wide cell gives to the columns under it were wrong. In the end 865 of 900 were Chrome's and 700 Firefox's, and in none did the two agree against Crane.

**Fix**: `randomTable(seed, level)` is a page's own function, so that both browsers and a Debug test build run the same text; the browsers' lines are kept in a file, and only Crane's are asked again. The comparison prints the first box that differs, the shortest page first. The pages that say something new are written into the page test by hand, with their answers.

**Takeaway**: **Write rows for the rules that you know, and let a seed look for the others: what two browsers agree on, and you do not have, is a defect whether a text says it or not.**
