# Spec Compliance: Parts of one rule are measured together

**Date**: 2026-12-26
**Lesson**: Where a rule has several parts that each round, a trial of one part measures a mixture that no browser has, and says the opposite of what the whole rule does.

**Why**: CSS 2 10.8.1 puts half of the leading above a line's letters, and the leading is the line's height less the font's ascent and descent. Crane rounded the ascent and the descent and cut the half down, as Chrome does. The three errors of one line mostly cancel out: the letters are whole pixels high, so a whole half leaves a whole line.

**What Happened**: The rounded half was the one that looked wrong (one line of code, against the specification), so it was tried alone. Of the boxes at which Chrome, Firefox and Safari agree on 36 saved pages, Crane had 84.3 % for 87.1, and react.dev fell from 100 to 15.5: each paragraph with code in it lost half a pixel. By that number the specification's way was worse than Chrome's, and the change was about to be put off. With all three parts exact it was 87.3 %, no page fell, and where two browsers agree and the third does not Crane stood with the two at 71.2 % of the boxes for 52.2.

**Fix**: Write down which numbers the rule has, and which of them the code rounds. Try all of them exact at once, in a scratch commit; count one by one only to learn which part costs what. Say with each number which parts it is of.

**Takeaway**: **A trial of half a rule is a trial of another rule: judge the whole one.**
