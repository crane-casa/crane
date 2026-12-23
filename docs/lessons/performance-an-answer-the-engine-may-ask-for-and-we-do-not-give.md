# Performance: An answer the engine may ask for and we do not give

**Date**: 2026-12-22
**Lesson**: Read the type through which an embedder hands the engine its callbacks, field by field, and again at every update of the engine. A callback we leave out is no error and no warning: the engine does the same work the long way.

**Why**: V8 gains faster ways in for an embedder one optional callback at a time. The configuration's constructor takes them with a default of null, so a new one breaks nothing, no test fails, and the row that would show it is one nobody wrote.

**What Happened**: `[...document.querySelectorAll('li')]`, one of the commonest lines in page scripts, took 20 times Chrome's instructions: V8 made an iterator and called into Crane twice for each element. `IndexedPropertyHandlerConfiguration` had grown two callbacks, `iterable_to_list` and `index_of`, which Chrome gives for NodeList. Crane's binding passed neither, and said so nowhere. No row of the suite spread a list, because every row had been written for a member of the DOM, and this is JavaScript's own iteration over one.

**Fix**: Both callbacks are given (src/runtime/engines/v8/list_arrays.zig), and the suite has a row for each way a script goes over a list.

**Takeaway**: **At each update of the engine, read the constructors of its handler configurations and its template options for what we do not pass, and measure the JavaScript a page writes around our objects, not only our objects' members.**
