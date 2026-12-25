# Debugging: A struct assignment writes a field before it asks for the next

**Date**: 2026-12-24
**Lesson**: In `self.* = .{ .a = x, .b = self.next() }` the call sees the new `a`: Zig writes each field into `self` as it goes.

**Why**: A struct literal has a result location. Assigned to `self.*`, its fields are stored there one after the other, and a later field's expression that reads `self` reads what the earlier ones wrote. There is no copy in between, and no build mode says a word.

**What Happened**: The state of the line breaking rules (src/platform/kit/html_layout/line_breaks.zig, GitHub #1209) goes from character to character: the class of the last one, and what a rule asks of the ones before it, `contextOf()`, which reads the old class. The step was one assignment of both. Most lines of the unit tests were right, for most rules ask nothing of the context, and "(0,1)+(2,3)" ended a line before the "+": a closing bracket no longer knew that it stood behind a number. A model in another language had passed the same lines.

**Fix**: Make the value that reads the old state first, by itself, then assign:

```zig
const context = self.contextOf(unit);
self.* = .{ .unit = unit, .cp = cp, .context = context };
```

**Takeaway**: **When a struct is assigned over itself, every expression in the literal that reads it must come before the assignment.**
