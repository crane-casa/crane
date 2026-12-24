# Architecture: What a waiting edge holds must not lead back to its owner

**Date**: 2026-12-23
**Lesson**: An edge drawn for an owner with no wrapper holds the child strongly until the owner has one. It holds everything that the child reaches too, by any number of edges and by the tree that a node's wrapper keeps. If the owner is among that, the owner never ends, and no teardown comes that could end the wait.

**Why**: Two earlier lessons ask whether the child counts its owner (architecture-an-edge-from-an-unwrapped-owner-to-a-child-that-counts-it-is-a-cycle.md) and whether the owner's teardown ends the wait (architecture-a-hand-outs-edge-on-an-unwrapped-owner-is-a-strong-hold-until-its-teardown-ends-it.md). A child can pass both questions and still lead back. The wait is a root for the collector, and a path from a root to a wrapper of the owner's tree is enough.

**What Happened**: A media element makes its TextTrackList when a track comes into it, whoever puts it there. The list keeps its tracks by edges, the track of a `<track>` element keeps that element by an edge, and a wrapper of the `<track>` keeps its tree, in which the `<video>` is. So `box.innerHTML = '<video><track></video>'` kept every video that a page ever showed until the page ended (#1071). No test had it: the media tests read `video.textTracks`, which wraps the video. It was found by the test of another repair, which reads every [SameObject] attribute of every element natively and counts what stays, and there only as one list left behind; the videos themselves showed only in a test of the page.

The helper for this had a twin. An element's kept style ends its wait in `node_rare_data.keptEndHandOut` since lane mem1; `same_object.KeptChild`, which does the same for a media element, a document and a canvas, had a comment that said why it need not. The repair of one was never asked of the other.

**Fix**: The element gets its wrapper when it makes its first list (HTMLMediaElement.get_textTracks): all the edges are real then, and the cycle is the collector's. The wrapper lasts for as long as one of its tree does (dom.wrapper_tracing). And `KeptChild.endHandOut` ends an edge that still waits in every owner's teardown.

**Takeaway**: **Before an edge waits, follow the child to all that it reaches: its edges, the nodes that it holds, and their trees. If the owner is there, give the owner its wrapper first. When a kept store gets a repair, look for its twin. And keep one page test that puts one of each element in the document by innerHTML, takes it out, and counts by interface what is left: what script never touched is what no other test looks at.**
