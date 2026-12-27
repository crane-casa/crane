# Architecture: What made a pass start over has to outlive the start

**Date**: 2026-12-25
**Lesson**: A pass that throws its work away and begins again because of something that it met has to know that thing when it begins. If the clean start clears it, the pass meets it again, and throws the work away again.

**Why**: "Clear everything" is what a clean start is for, so whoever adds a field to the state adds it to the function that clears it, and is right for every field but one: the one that says why there is a clean start at all. Nothing fails in a test, for there is a limit on the rounds somewhere, which was made for another case, and the last round is one that gives something up.

**What Happened**: The layout keeps where each line of text is only in a tree that has columns (`Tree.has_columns`), so the first columns of a page have all of it laid out once more. `Tree.clear` set the flag back. In a page whose columns are in a size container, what is in that container is laid out in a later round, once its size is known: the columns came up again, the flag went from false to true again, and the whole page was laid out again, 16 times and twice for each container, until the limit for containers that never settle cut it off. The last round reads every style as it is at that moment. Two elements whose style was not yet known had none, and no box: they were missing on the page. It took a random round in a Debug build to see it; every page that was written by hand was right, and took 20 layouts for one.

**Fix**: The flag stays when the tree is cleared, with a comment that says what would happen else, and it is set where a style first comes into the tree, before anything is laid out, so that most pages begin with it.

**Takeaway**: **When a pass can start over, make a list of what it can start over for, and look for each of these in what the start clears. And count the starts in a test: a limit that ends the loop hides it.**
