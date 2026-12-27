# Testing: Count Which Mistakes Your Random Cases Would See

**Date**: 2026-12-26
**Lesson**: How many random cases an algorithm passes says nothing of what they look at. Write the algorithm a second time, the plain way, build one mistake after the other into the copy, and count the cases that see each. The few that see them all are the test.

**Why**: Random cases come from a generator, and a generator has habits: how deep, how many names, how long a selector. Where a mistake needs more than its habits give, thousands of cases pass by it. The number is large, and everybody believes it.

**What Happened**: The matcher of an SVG picture's style sheets (GitHub #1766) was put to 4,000 drawings made by chance. Chrome, Firefox and Safari agree on 3,831 of them, and Crane gave their color for every one at its first build. That was reported as very good. Then a second matcher was written in a hundred lines of a script, the way the standard reads: it goes back, and calls itself. It gave the browsers' color for all 3,831 as well. With one mistake built into it, that it looks at the nearest ancestor or neighbour alone, it still gave the right color for 3,829: two drawings saw the very thing for which Crane's matcher had been designed without going back. 40,000 more drawings, deeper and with fewer names, had 430 that see it. The browsers need not be asked for those, for the plain matcher speaks for them, and Crane agreed with it on all 40,000. 39 more mistakes were built in, one at a time, and out of 7,235 drawings a script chose the 73 in which 39 of the 40 are seen five times or more. Those are in the tree (tests/platform/fixtures/drawing-rules.txt), 33 KB, and the three browsers were asked for each.

**Fix**:

1. Let the browsers answer a few thousand random cases. Where the three agree, that is what is right.
2. Write the algorithm a second time, from the standard, the slow and plain way, in another language if that is quicker. It must agree with the browsers on all of them; then it can answer any number of cases that nobody has to ask a browser for.
3. Give it a parameter that names a mistake: takes a child for any descendant, weighs an id as a class, forgets what comes before the last part. Count the cases whose answer changes. A mistake that few cases see means that the generator has to change.
4. Choose the smallest set in which each mistake is seen a few times, ask the browsers for that set once more, and commit it with its answers.

**Takeaway**: **"All 3,831 agree" is a number about the generator. Ask of each mistake that you can think of how many of the cases would see it.**
