# Architecture: What an object needs to outlive a collection is made by the first one that finds it alive

**Date**: 2026-12-24
**Lesson**: A handle, an anchor and a table entry serve an object that a collection meets. Most objects are dead before any does, so make them there, for the few that live, and give a new object nothing but its record.

**Why**: The cost of an object is made up of what it is and of what stands beside it so that it can be found, traced and ended later. The second part is written at the birth because that is the one moment that the code is sure to see. For a page's events, headers, matrices and walkers it was more than half of the whole: about 1,000 of the 2,560 instructions of `new EventTarget()`, against 1,660 in Chrome for all of it. No part of that could be made cheap enough. It had to go.

**What Happened**: Two rounds before this one had taken the constructors from 3,700 to 2,560 instructions by making each step smaller, and what was left was V8's own work for the three things: a traced reference, a persistent handle on the C++ heap, an entry in the pointer table, and the taking back of each. The first plan put all four, the record too, off until a collection. A trial showed the gain and a second thing: whoever asks for an object's record while it is young (an edge, a keep, an isolated world) would have had to have it made in the middle of something else. So the record stays, 40 bytes that the pool gives and takes in a few instructions, and it is what makes the rest simple: a young object is a record whose word names no handle yet.

Then, in the order in which it hurt:

- **The object still has to lead to its record.** A pointer in it needs the table entry that was to go. A number does not: the record's place in the pool. A generation beside the number comes round again; the object itself does not, so a number is checked by whether the record it names has this very object.
- **A young collection moves objects and says nothing.** V8 asks its weak handles after it has copied what lives, and one handle to a dead object of ours is enough to be asked at that moment. The rest is two reads of its heap, which no public header has. They stand in one file, are switched off for every V8 but the one that they were read from, and every Debug build has V8's own weak handle beside each object and compares the two at every collection. That found nothing wrong in the reads and three things in our code.
- **An object that lives needs less than was thought.** It needs a handle; the anchor only if it holds something that the collector is to ask it for. So a kept EventTarget became cheaper as well, which nobody had planned.
- **What was settled late has to be as if it had been settled at once.** The first version gave each survivor one kind of handle, and four tests of which wrappers a young collection may drop failed. The rule that decides the kind at birth decides it then, too.

**Fix**: src/runtime/engines/v8/young_objects.zig has the whole account; v8_wrapper.cpp "YOUNG OBJECTS" the order of V8's steps. Gecko's nursery wrappers are the same idea with a call of the engine's for the question (CycleCollectedJSRuntime::NurseryWrapperAdded).

**Takeaway**: **When every step of a birth is small and the sum is still too large, ask of each step who needs it: what only a survivor needs can be made by the collection that finds it alive.**
