# Architecture: V8's own queue of functions loses where a callback threw

**Date**: 2026-12-22
**Lesson**: A function put on V8's microtask queue as itself (`MicrotaskQueue::EnqueueMicrotask(Local<Function>)`, a CallableTask) is the shortest path there is, but V8 makes the message of what it throws after its frames are gone. A thrown string or number is then reported with no place, and the message no longer says whether the script was muted. Queue a native task whose record holds the function, and call the function from it.

**Why**: The queue runs a CallableTask from a builtin. When it throws, `RunMicrotasks` catches the exception in assembly and calls `Runtime_ReportMessageFromMicrotask`, which makes the message there: `MessageHandler::MakeMessageObject` finds no JavaScript frame, and an Error object is the only thing that still carries a stack of its own. HTML "report an exception" needs the place for every value, and "muted errors" needs the script.

**What Happened**: GitHub #665 asked why `queueMicrotask` cost three times Chrome's instructions. The fast answer looked like V8's own queue: no native task, no wrapper around the function. A probe before any code showed `throw 'x'` reported at line 0 from it, where Crane, Chrome, Firefox and Safari all name the line. Blink's EventLoop keeps the callback in its own deque behind one native task, and JavaScriptCore's queued task of WebKit reports from inside the call: neither has the problem.

**Fix**: `engine.queueFunctionMicrotask` keeps the native task and takes everything around it away: the function's handle is one word in the recycled record (`ffi.GlobalSlot`), the binding's own handle is moved into it, there is no host record and no kept incumbent, and the call goes the way every callback of one realm goes, with a TryCatch on the frames that threw. tests/html/evt657_r5_microtask_test.zig pins the reported place of a thrown string for both ways of queueing.

**Takeaway**: **Before handing a callback to the engine's own queue, throw a string from it and read the reported line. The queue that is cheapest to enter may be the one that forgets where the exception came from.**
