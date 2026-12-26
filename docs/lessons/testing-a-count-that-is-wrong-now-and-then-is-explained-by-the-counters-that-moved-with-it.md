# Testing: A Count That Is Wrong Now And Then Is Explained By The Counters That Moved With It

**Date**: 2026-12-25
**Lesson**: Before you guess why a counted test sometimes counts more, make it print every counter that moved, run it a few hundred times at once so that the machine has a load, and compare the runs that were wrong with those that were right.

**Why**: A flake of a count leaves one number behind. It fits many stories, and each is quick to believe. The engine's other counters (`engine.diagnosticCounters`) moved in the same span and say what was made.

**What Happened**: The test that counts the handles of 200 fired events (GitHub #1287) counted 458 on a loaded machine where it counts 404 on a quiet one. Two readings of the code gave two causes, each with its arithmetic: listeners that were stopped for 5 ms, two handles each. A run with slow listeners disproved it: four handles more, not 400. Then the test printed the difference of every counter, and each run was a launcher of its own, 400 of them, 80 at once: 30 runs had 458, each with two platform objects more (`node_anchors_made` 2). They were the entry of the page's first long task and its attribution: the counted script had taken more than 50 ms.

**Fix**:
1. In the test: two `diagnosticCounters` around the span, and a print of each pair that differs, when the count is not the usual one.
2. `seq 400 | xargs -P 80 -I{} bash -c 'test_launcher tests-html --jobs=1 --alone-runs=0 "--filter=<the test>" > out/{}.txt 2>&1'`, at `nice -n 19`: every run's output is kept. (`--verify` prints the first failure's alone.)
3. The repair is proved in the same way: a thousand runs, none beyond the usual count.
4. What the machine's time can add is taken out at the source: a page whose clock stands while a script runs (`Page.openStill`, `.virtual_clock`), rather than a wider bound.

**Takeaway**: **A number that is wrong now and then is not explained by a story that gives that number, but by the other numbers that changed with it.**
