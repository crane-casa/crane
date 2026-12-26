# Testing: A Random Page Puts Children Where a Script Can, Not Where an Author Would

**Date**: 2026-12-26
**Lesson**: The list of parents in a random test is every element that a script can append to, those whose content model is nothing first of all.

**Why**: `br.append(div)` is a page that nobody writes, and that every script can make: the parser never nests there, the DOM does. A generator that is written with HTML's content models in mind leaves out exactly the parents that the code was never asked about.

**What Happened**: GH #1642. The layout kit's random trees had run many thousand times, each layout in part compared with a whole one. Their list of parents had no `<br>`, since nothing is ever in one. A page's script put a right-to-left scroller into a `<br>`: it got a box that nobody lays out, and the question how wide its contents are read a list that was still empty, so the browser ended. Random pages whose script appends to any element of the page found it after some two hundred pages, in each of the five that went wrong.

**Fix**:
1. The parents of a random test are taken from what `appendChild` allows. Where a kind of element shows no children, the test says so: nothing of the child has a box.
2. A side table that is made when somebody first needs it answers for whom it has nothing, in one function that every reader goes through (`Near.contentsOf`), and not with an index that the reader believes to be there.

**Takeaway**: **A random test finds what its author did not think of only where the generator does not think either.**
