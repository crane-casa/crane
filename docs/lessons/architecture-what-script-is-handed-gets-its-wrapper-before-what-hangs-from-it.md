# Architecture: What script is handed gets its wrapper before what hangs from it

**Date**: 2026-12-23
**Lesson**: An object that a call is sure to answer with is wrapped first, and only then tied to its parts: a tie to an object with no wrapper waits for one, and waiting costs more than the tie.

**Why**: Edges and keeps are V8's: a field or a private property of the wrapper, a strong handle. With no wrapper yet the adapter writes each down, finds it again when the wrapper is made, and does it then.

**What Happened**: `element.animate()` made the Animation, its effect and its timeline, tied them, kept the Animation alive while it plays, and wrapped it at the very end, when the binding returned it. Two edges and one keep were recorded, looked up and done again: 9,800 of the call's 62,000 instructions (GitHub #968).

**Fix**: `engine.keepInNativeFrame(animation)` right after the object is made: it has its wrapper from there, and the wrapper stays until the binding call returns. The edges are stores.

**Takeaway**: **If script will be handed the object anyway, make its wrapper first. An object that is mostly never seen by script (a list's items, an event nobody hears) is the other case: that one waits.**
