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

**Takeaway**: **The size of a random test is right when it sees a known fault as often as before: run the old form and the new one on the same faulty program before you throw the old one away. If neither sees it, the page lacks something, not the count.**
