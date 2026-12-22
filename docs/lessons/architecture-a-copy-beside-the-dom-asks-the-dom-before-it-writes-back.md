# Architecture: a copy kept beside the DOM asks the DOM before it writes back

**Date**: 2026-12-21
**Lesson**: The live HTML parser kept, for the last Text it made, the node, its slab generation and a copy of the text, and took a matching generation as proof that the copy was still the text. A generation says the node is the same one, not that nobody wrote into it.

**Why**: The parser appends each new run to its copy and then sets the whole copy as the Text's data, once per run and not once per character. Between two feeds (two document.write calls, two network chunks) script runs, and it can write into that same Text. HTML's "insert a character" step 5 appends to the Text's data, which is what the DOM has now.

**What Happened**: Lane ins653 wanted textContent to write into an element's one Text when nothing holds it (GitHub #653, D20). The integrator asked whether the parser counts as a holder. It does not, and reading why showed a bug that was there already: `d.write("<p>A"); p.firstChild.data = "new"; d.write("B")` gave "AB" in Crane and "newB" in Chrome (#740). Making the parser a holder would have hidden the bug from D20 and left it for every script that writes `data`.

**Fix**:
1. Where the copy is about to be extended, compare it with the live data, and take the live data when they differ. Skip the comparison only while the copy is ahead of the DOM and nothing could have run (`pending_text`).
2. Do not solve it with a holder or a flag at the other writer: every other writer keeps the bug.
3. Test the copy's owner alone, over a live value that changes between two feeds, and the whole path with a page (tests/html/ins653_parser_live_text_test.zig).

**Takeaway**: **A generation check proves which object it is, not what is in it. Code that keeps a copy of DOM state across a point where script can run compares the copy with the DOM before it writes the copy back.**
