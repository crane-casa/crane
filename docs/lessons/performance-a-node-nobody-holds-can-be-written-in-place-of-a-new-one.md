# Performance: a node nobody holds can take the new value in place of a new node

**Date**: 2026-12-21
**Lesson**: "String replace all" makes a new Text and frees the old one. Where no reference to the old Text exists and nothing hears it leave, the two cannot be told apart, and the old one can take the new data. The reference counts are the proof.

**Why**: textContent = "x" over one Text is what frameworks do for every text update. Of its 10,900 instructions in Crane, about 5,700 made one Text and freed another. No amount of work on allocation removes a cost that need not be paid.

**What Happened**: Lane ins653 D20 (GitHub #653, [ruling ins653-32]) added `mutation.replaceOnlyText`. WebKit does the same for innerHTML (editing/markup.cpp canUseSetDataOptimization: "as long as script can't observe the difference"); Blink and Gecko always make a new Text. The list of ways to see the difference is the design: a holder (a wrapper is one), rare data (listeners, an assigned slot), a mutation observer, a live range or a NodeIterator in the document, a shadow host or slot as the parent, a parent kind with children changed steps, a generic step that takes a Text, a CDP client. Each is one load or one test, because earlier rounds had put the answers in the node's count and the document's bits.

**Fix**:
1. List every way the replaced object could be seen, from the algorithm's own steps, and write one test for each that expects the full path.
2. Ask the structures that decide those steps (the counts, `DocumentBits`, `node_steps.noStepForText`), never a list of names kept by hand: a step registered later is then covered.
3. Run what the full path would still have told others: the tree version, the style that reads the text, the children changed steps.
4. Look for copies that are not holders, such as the parser's text (see "a copy kept beside the DOM asks the DOM before it writes back").

**Takeaway**: **Before making an allocation cheaper, ask whether the object has to be new. If the counts say that nobody can tell, write in place, with one test per way to tell.**
