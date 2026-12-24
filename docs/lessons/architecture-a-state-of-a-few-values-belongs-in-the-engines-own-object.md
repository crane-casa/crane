# Architecture: A State of Nothing or a Few Numbers Belongs in the Engine's Own Object

**Date**: 2026-12-23
**Lesson**: Where a platform object is only its interface, or a few values that no other code keeps a pointer to, give it no instance: put the values into the internal fields of the JavaScript object, and make the instance when something asks for the platform object itself.

**Why**: Everything beside the JavaScript object has to be made, found again and ended: a state in Crane's heap, a record of its wrapper, an anchor on the engine's C++ heap, a weak reference that each young collection judges, and an end in some safe point's queue. For `new EventTarget()` that is 1,600 of 2,600 instructions, for a DOMRect the same around four numbers. The engine's own object costs what the engine takes for any construct call, about 950, and its young generation gives it back without telling anybody.

**What Happened**: Rounds of work on the constructors (#650, #1014) had brought each part down - one entry to link the wrapper, ends in runs, storage that goes to the next object - and the floor stayed at twice Chrome's. What was left was not one dear part but that there were six of them. `new DOMParser()`, whose steps "do nothing", went from 4,080 to 1,008 instructions when the object had nothing beside it (#1013), and then the same field that says "this is a DOMParser" took a rectangle's four numbers (#1041).

**Fix**:

1. The template of such an interface gives its objects internal fields: the first says that the state is there and of which interface, the others are the values, as the script gave them where they are the script's.
2. Members whose receiver the engine checked (`v8::Signature`) read the fields; the check is what makes reading at a fixed place safe, so every interface that inherits such a one has to be one too.
3. Every way from an object to its instance is one function (v8_wrapper.cpp `instanceOfObject`): that is where the instance is made and bound when somebody does ask, and nothing else has to know.
4. The test's oracle is an object of a subclass, which has an instance: every member, argument and use of the two is compared.

**When not**: An object that is always asked for something its fields cannot answer - an EventTarget gets its listener in the next line - only pays twice. A number that falls in a benchmark of `new X()` and rises in every page is no gain.

**Takeaway**: **When every part of a cost has been made small and the sum is still twice the target, ask which of the parts have to exist at all.**
