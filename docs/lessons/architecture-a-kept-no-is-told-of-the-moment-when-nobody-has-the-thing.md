# Architecture: A kept "no" is told of the moment when nobody has the thing

**Date**: 2026-12-25
**Lesson**: An answer that is kept until somebody says that it may be another one has to hear of the change also where the thing that it is about is not there at that moment: the next one that comes has the old answer.

**Why**: Whoever tells of a change looks for what the change is about: "the focus has left this frame; what has the focus in it?". Where that is nothing, there is nobody to tell anything of, and the code returns early. But what is kept is not the state of an element. It is the state of the frame, under a key in which the element is only a part.

**What Happened**: A read of a style asked at each turn whether the focused element of the document matches `:focus`, for which it went through all frames of the tab (3,000 instructions). The answer was kept (GitHub #1121), and the code that tells of a focus that crosses the edge of a frame moved the revision in its key. That code took the document in the frame and what is focused there, and returned where nothing was. A text field in a frame loses the focus to a button of the page around; the field's document lets go of it before the frame does; so the crossing found nothing and told nothing. The field got the focus again: the same document, the same field, the same revision, and the kept "no" of the moment in between. It matched `:focus`, took what was typed, and had the style of a field without the focus, in the released version (GitHub #1579).

A check stood beside the kept answer, which a Debug build compares with a fresh one at each read. No test focused a field in a frame twice, so it never spoke. A test about something else did (a select's picker in a frame that is hidden, opened again).

**Fix**:

1. The crossing is told of the document, with what is focused in it or with nothing.
2. For an answer that is kept, write down what its key is made of, and for each part who moves it; then read each of them for an early return.
3. A test of a kept answer has the round: yes, no, yes again with the same key.

**Takeaway**: **An early return because "there is nothing to tell" is right for an event and wrong for a cache.** The event is about a thing that is there; the cache is about the next one that comes.
