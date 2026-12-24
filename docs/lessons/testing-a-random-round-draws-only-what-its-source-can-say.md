# Testing: A random round draws only what its source can say

**Date**: 2026-12-24
**Lesson**: When a random round differs, look first at whether the state that it drew can come from the real producer. Where the producer has a rule that excludes it, the generator gets that rule too, with a comment that names it.

**Why**: The layout's random rounds make their own styles, and not by the style engine. A style engine corrects what it computes: an element in the top layer with `display: contents` is a block there (CSS Position 4 3.1), so no layout is ever asked for a box of the other kind. The generator set `top_layer` on any positioned style, one of `display: contents` as well. The text in such an element has the element's style, so it counted as a box in the top layer whose element has none, and the kept layout and the whole one ordered it in two ways.

**What Happened**: One round in about two hundred said "another order of nodes" (lane bugs808, GitHub #1048), after 25 green ones. The first reading was of the code that keeps the painting order, which was right. The two trees that the round printed were equal; the difference was the style of a text whose parent had no box. A page test of the same batch already held the producer's rule ("`contents` makes it a box"), and it took one search to see that the round had drawn a state that no page can have.

**Fix**: The generator draws no such style, with the reason beside it, and the protocol's comment on the field says that the source gives none. The code that keeps the order stayed as it was: a guard there would have been for nobody.

**Takeaway**: **A difference that a random round finds is a bug of the code or of the generator, and the producer's own rule says which: check it before you repair the consumer, and write the rule into the generator and into the interface's comment.**
