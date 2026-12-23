# Architecture: Say what the caller reads of a result, not only its type

**Date**: 2026-12-22
**Lesson**: An operation whose result type is `any` has to be ready for a caller that keeps the value, and pays for it on every call. Let the caller say what it reads of the result, and the call can answer that and keep nothing.

**Why**: A type says what a value can be. It does not say that the caller looks at one bit of it. An implementation that knows only the type takes the path that is right for every caller.

**What Happened**: Lane evt657 gave callbacks that return nothing one direct call into V8 (GitHub #665), and event listeners fell from about 13,000 instructions to 3,619. Event handlers - `onclick`, `onmessage`, `onload` - return `any`, so they stayed on the general way: a handle of its own for the function, each context, each argument and the result, 9,283 instructions, 1.57 times Chrome's. All the handler's algorithm does with the result is look whether it is exactly false (HTML 8.1.8.1 step 5). Nobody noticed for five rounds, because every measured page used addEventListener. It came up as the largest part of a MessageChannel's round trip, whose two ports have an `onmessage` each.

**Fix**: `engine.CallbackFunction.return_boolean`: the caller looks only whether the value is exactly true or exactly false, so the engine may answer undefined for any other. The adapter compares the value's identity inside the call, on the locals of one frame, and the handler takes the call its listener would (GitHub #854). The field says nothing about a callback of another return type: onbeforeunload's returns text, which is converted as before.

What the sentence in the protocol must hold is its limits, and each limit has a test: the look converts nothing and runs no script (an object that logs every way of being asked), `document.all` is not false though ToBoolean says so, and each case runs through both ways of calling a handler and must answer the same.

**Takeaway**: **Before giving a slow path up as the price of a general type, read what its callers do with the result. If they look at one bit, put that into the call's contract. And when a hot path is repaired for one caller, list the others that still take the old way, and count one of each.**
