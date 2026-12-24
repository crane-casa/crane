# Architecture: `comptime` takes the rest of the condition, and a `!` before it negates all of that

**Date**: 2026-12-23
**Lesson**: `!comptime a and !b and !c` is `!(comptime (a and !b and !c))`: true for every type where `a` is false, whatever `b` and `c` are.

**Why**: In Zig's grammar `comptime` is followed by a whole expression, not by one operand, while `!` binds to what comes next. So the `!` that was meant for the first operand negates the conjunction. Nothing warns: both readings have the same type.

**What Happened**: "V8 checks the receivers of this interface's members" was written `!comptime isGlobalInterface(I.Meta) and !eql(I.Meta.name, "EventTarget")`. For an interface that is no global the inside is false, so the answer was yes for every one of them, EventTarget too, against the comment above it - which nobody noticed, because its members work with the check. Then two more operands were added for the interfaces whose objects have another template (GitHub #945). They changed nothing: V8 refused every direct member of such an object, `el.classList.length`, with "Illegal invocation", while the members without a direct one worked.

**Fix**: No `comptime` where the scope is one already (a container-level `const` in a generic); elsewhere parentheses, `comptime (!a and !b)`. A search for `!comptime` with an `and` or `or` behind it found no second place in src/ and tests/.

**Takeaway**: **Write `comptime (...)` with its parentheses, never `!comptime a and b`; and when a condition gets a new operand, look at one type for which it must now answer otherwise.**
