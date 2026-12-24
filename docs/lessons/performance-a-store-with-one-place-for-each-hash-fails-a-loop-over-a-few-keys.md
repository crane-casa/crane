# Performance: A Store With One Place for Each Hash Fails a Loop Over a Few Keys

**Date**: 2026-12-23
**Lesson**: Count what a store of recent answers gives a page that asks for a handful of things in turn, not one thing over and over: with one place for each hash, a few keys are enough for two to push each other out for good.

**Why**: Keys meet much sooner than places run out (the birthday problem). In 64 places two of ten keys share one more often than not, and of sixteen 86 times in 100. Two that share a place never both stand: a loop over them misses each time, however long it runs, so the store costs more than none.

**What Happened**: The parsed URL of a link went from the link to a store of its Browser, 64 places by the hash of the href (GitHub #963). The new link that the change was for took 0.64 of its instructions, and one link asked over and over took what it took before, so the count of the change was good. A benchmark of sixteen links asked in turn, which nobody had counted, took 1.62 times as many: two pairs of the sixteen shared a place. Forty links of a menu took four times as many (GitHub #1044).

**Fix**:
1. Look a key up in a chain, or in several places, and let the oldest go first; then what limits the store is its size, and a loop that fits in it finds everything.
2. Take the size from what is asked in turn: here a long page's links, and from the browsers, whose own store ends at 512 entries, which counting the same loop at 200, 300, 500 and 520 links shows at once.
3. Limit the bytes too, when a key can be long.
4. Count loops over 1, 16, 40, 100 and 1,000 keys before the change is handed in, and write the test by the number of misses: each key of a loop is worked out once.

**Takeaway**: **A store of recent answers is as good as the longest loop that it holds: count it with many keys in turn, never with one.**
