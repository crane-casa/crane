# Testing: Make a Random Test Smaller Beside Its Old Form, With a Fault in the Engine

**Date**: 2027-01-01
**Lesson**: A random test that was made cheaper passes, as it did before. Whether it still sees what it was written for is known only when both forms have run as often on one program with a fault in it.

**Why**: Three things make a smaller random test see less, and none of them shows while it passes. What is compared after every third step misses what the next step puts right: a stale style heals when the element changes again. A page that has less of each thing may lack the two things that have to meet. And a random test may never have seen its fault, so that its size says nothing of its worth.

**What Happened**: Dear tests of `tests/html` were made smaller (GitHub #2043), and passed. When the faults were put back, five of the first twenty saw theirs less often than before: `:has()` pages that were compared after every third change instead of every one, a page of moving effects with seven times of ten for nine, one of the states of a host with six of ten for ten. They went back to their old size. The question found as much the other way. Two old forms saw nothing in eight runs of the fault that is nearest to their subject, and a third saw it once: lists whose elements never had their rules looked for again, elements shown and hidden in which each class changed something of the element itself as well, forms with so many kinds of controls that hardly any fieldset went from valid to invalid. With one kind of change more they saw it seven or eight times of eight, for half of the work or less.

**Fix**:
1. The fault stands in the engine behind a switch of the environment, so that one build has them all, and each costs a minute to ask.
2. The old form stays beside the new one under another file name while this goes on, and both run eight times or more, each time with another seed. The new one stays only if it sees the fault as often.
3. What a run draws is its own (`tests/html/own_seeds.zig`), and the seed is printed when the test fails. Ten pages that are others in each of three hundred runs a day see three thousand; forty that are always the same see forty.
4. Steps that are compared seldom are for what stays wrong. Where the next change heals, each step is compared, and the pages get fewer instead.
5. A page that is held against a copy of itself in the same engine cannot see a fault that both have. Such a one needs an answer from elsewhere: a model in script, a query for the same thing, another browser.
6. Count how many pages did what the test is about. Three of four pages of the table of known styles had no known style at all: each ran to its end and said nothing. Such a page is left after its first steps, and the run goes on until enough of them had some.
7. Where the fault needs two things that disagree, draw them so that they always do. A page whose rules set any of twelve properties hardly has two sheets whose order matters; one whose rules all set the same two, each to a value of its own, shows each change of the order.

What else a test pays for without seeing more, in the same work: garbage made of small objects where V8 wants bytes (`new Array(1 << 14).fill(0)`: one test went from 55 to 11 billion instructions by that line alone); ten properties read by a script, of which a development build proves each by a whole style (`random_pages_and_copies.zig` `Beside` reads each style once and compares all of it); rounds of 20,000 reads while a compiler works on another thread, where 500 end as soon as it is done; and 65,536 levels on a large stack, where a fourth of them on a fourth of the stack ends the same recursion.

**Takeaway**: **The size of a random test is right when it sees a known fault as often as before: run the old form and the new one on the same faulty program before you throw the old one away. If neither sees it, the page lacks something, not the count.**
