# Architecture: An edge to a node of the same tree holds the tree against itself

**Date**: 2026-12-22
**Lesson**: Before drawing a traced edge, ask what already keeps its target; an edge between two nodes the wrapper walk already joins adds no life, but it makes wrappers and can hold garbage.

**Why**: A traced value needs a wrapper to point at, so drawing the edge makes one for each end. Until the collector has seen the owner's wrapper, the edge waits as a strong handle. If its target counts as part of the owner's own tree, that strong handle holds the owner: the tree is garbage that keeps itself.

**What Happened**: A `template` drew a traced edge to its contents and the contents drew one to their document, at parse time (GitHub #779). The walk that joins node wrappers (`dom.wrapper_tracing`) already visits the host-including tree, so the edges kept nothing that was not kept. But every parsed template made two wrappers no script had asked for, and a template dropped before a collection saw it stayed until its page ended.

**Fix**: remove the edge, and prove the walk covers what it covered: hold only ONE thing at a time (a node above the template, `content`, a node inside, `content.ownerDocument`), run a full collection, and check identity, expandos and a WeakMap keyed by the contents; then the same after `adoptNode`.

**Takeaway**: **An edge is a cost and a hold. Draw it only where no walk already joins its two ends, and count the wrappers a parse makes when script asked for none.**
