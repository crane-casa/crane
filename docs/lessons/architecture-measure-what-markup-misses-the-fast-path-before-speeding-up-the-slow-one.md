# Architecture: Measure what markup misses the fast path before speeding up the slow one

**Date**: 2026-12-21
**Lesson**: When a fast path exists, check first which construct in a slow row's actual input sends it down the slow path. One missing construct can cost more than every slow-path optimization in reach. Widen the fast path to that construct, held to the slow path by a differential, before redesigning the slow path.

**Why**: A validate-then-build fast path rejects a whole input for one construct it does not take. The row then pays the full tokenizer, tree builder and DOM construction for every node, not just for the one construct. Optimizing the full parser trims a few percent of a path the row did not need to take at all.

**What Happened**: Lane parse2 (GitHub #651) spent round 2 on the full parser.
- The full parser work: a construction site in place of the conversion pass, token spans, tag-id dispatch, caching, and text written once. Each step gained 1-4% on parser.inner-html-large or lost a little.
- Then it checked why the row's markup missed parse1's fast fragment parser. Two constructs did it: "&mdash;" (the fast parser took six named character references) and `<table><tr><td>`, which needs an implied tbody.
- Widening to every named reference ending in ";" cut the table-less variant of the markup by 39%. A restricted table model then cut the row itself by 37-44%, on macOS two-point counts.
- Records mode for the full parser, the approved design's next step, was then sized from branch stacks at about 4% of DOMParser's row. The tokenizer's per-tag path, at about 11M of DOMParser's 121M per operation, came first.

**Fix**:
1. For each slow row, find the first construct the fast path rejects in its real input. A rejection counter, or a parse of the row's markup with the fast parser alone, answers it.
2. Widen to that construct only where the fast path can produce the full parser's tree exactly. Reject the rest ("&nGt;" decodes longer than written; an implied `</td>`; foster parenting).
3. Hold it with a differential against the full parser: html5lib cases plus a fuzzer weighted to the new construct, with an assertion that the fuzzer actually reaches the fast path for it.
4. Only then size the slow-path redesigns, from branch stacks of the rows the fast path cannot take.

**Takeaway**: **Before optimizing a slow path, find what keeps the row off the fast one: one table model took 37% off a row that a whole round of slow-path work had moved by single digits.**
