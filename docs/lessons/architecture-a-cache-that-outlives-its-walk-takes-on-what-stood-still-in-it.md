# Architecture: A cache that outlives its walk takes on what stood still in it

**Date**: 2026-12-24
**Lesson**: Before a result that was kept for one walk is kept for the document, list everything that cannot move inside a walk and can between two: each is an input that the cache never had to name.

**Why**: Inside a style update no script runs, so a cache made for it is right although it depends on more than its key says. The key looks complete because nothing ever contradicted it.

**What Happened**: The rules that match an element's path (its name, its named classes and attributes, and those above it) were kept for one update. They are now kept for as long as the rules are the same ones (GitHub #1086). The key was the path and the rules' epoch, and every test of the walk passed. Three inputs had been missing from it all along:

- the language that a `<meta http-equiv="content-language">` gives the page, which `:lang()` reads where no element says one. A script that changed it left every kept answer as it was. (It turned out to be a bug without the cache as well: the styles that were there were not told either, #1146.)
- whether the match that was recorded had the ancestor filter. A walk has it for the element it is at and not for those above it; with the answers of both in one cache, a Debug build found marks that one kind of match leaves and the other does not.
- the numbers that stand for class and attribute names: they are given again once nobody has the name. In a walk nobody can let one go.

**Fix**: For the change of lifetime, go through the function that computes the value and write down each thing it reads that is not in the key. For each say what ends the cache when it moves: a holder (each path holds its names), an epoch that the writer moves (`StyleEngine.defaultLanguageChanged`), or the same setting at every fill (a path is always recorded with the filter).

**Takeaway**: **A key is complete only for the lifetime it was chosen for. When a cache lives longer, ask of every input again who can move it now.**
