# Architecture: A hot call that gains a second caller takes the difference at compile time

**Date**: 2026-12-22
**Lesson**: A record passed on every hot call must not grow fields for a rare caller. Make what differs a constant of the call - a shape the compiler sees, an entry point of its own - and count the first caller's row again before the round is called done.

**Why**: On a path of 180 instructions a field written, a field read and a test not taken are each visible. Four fields and two tests were 66 instructions a call, 1.8%; the row that makes twenty such calls an operation rose by 3.6%, over the bar every change is held to.

**What Happened**: Round 9 of lane evt657 had made one short call for the listener that script's own dispatch reaches, with a record of eight fields. Round 10 let mutation observers use it. An observer's callback has a sequence before its last argument, so the record gained its length, a function to wrap each record, one to note the time and their data, and the argument became optional. The observers' row fell by 1,270 instructions, as wanted. The listeners' row rose from 53,142 to 55,039, and nothing in the change spoke of listeners.

**Fix**: The observer's call has a record of its own, which holds the listener's and the sequence's fields beside it, and an entry point of its own. The body is one always-inlined function that both entries call, with a constant null where a call has no sequence; on Zig's side the arguments are a tuple whose length is known at compile time. Round 11's event handlers got the third entry the same way: what they return is looked at in theirs and nowhere else.

**Takeaway**: **When you generalize a hot function, count the row it was made hot for, not only the one you are changing it for. What a call has none of should not be compiled into it: a comptime shape and one entry point a shape cost nothing at run time, a field "that is usually null" costs every caller.**
