# Architecture: Stop a fast path at the first token it does not take, instead of rejecting its whole input

**Date**: 2026-12-21
**Lesson**: A fast path that takes all of an input or none of it serves only inputs made for it. The same rules, run from any point where the slow path stands to the first token they do not take, serve every input, because a rejection then costs one token.

**Why**: The fast fragment parser (GitHub #651) validates a whole innerHTML string and rejects it for one image. A document always holds something it does not take (a doctype, a head, scripts), so DOMParser, document.write and page loads never reached it, and paid the tokenizer, the tree builder and a node-by-node insertion for markup that only ever inserts and pops.

**What Happened**: Lane parse2 had planned a redesign of the slow path for documents: element records in place of tree nodes, and a separate mode for the scripted parser. The stage profile put that at about 4% of the DOMParser row. DOMParser cost about 31 M instructions more than innerHTML of the same markup, and all of that was the token-by-token path. Teaching the tree builder to take a "content run" - the fast parser's scan from a start tag to the first token it refuses, its nodes built detached and inserted once, only the elements left open pushed onto the stack of open elements - took 21% off DOMParser and 31% off document.write, in the fragment, document and scripted parsers at once, with no second mode.

**Fix**:
1. Give the fast path's scan two extents over the same rules: the whole input or nothing, and as much as it takes.
2. Write down what the slow path's state must be where a run may start: every step its rules skip must do nothing there (`TreeBuilder.runBase`: insertion mode, scope, formatting elements, foster parenting).
3. Write down what the run must leave for the next token: the open elements, the formatting list and its markers, the insertion mode, frameset-ok.
4. Hold it to the slow path in the same binary, with a switch that turns runs off: hand-written boundary cases, a fuzzer that breaks simple markup at random, the scripted parser fed in random pieces, and a count that shows the runs engaged.
5. Watch the tokens a run ends before. Whitespace in a table followed by "< " is one stretch of text to the tree builder, so a run may not take the whitespace alone: the fuzzer found that one, not the reading.

**Takeaway**: **If a fast path refuses an input for one construct, make it stop there and hand over, not give up: the rules stay the same and every caller of the slow path gains.**
