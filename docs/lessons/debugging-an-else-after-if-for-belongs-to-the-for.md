# Debugging: an `else` after `if (x) for (...) { }` belongs to the `for`

**Date**: 2026-12-22
**Lesson**: In Zig, `if (ok) for (items) |i| { ... } else clear();` clears when the loop ENDS, and does nothing when `ok` is false.

**Why**: A Zig `for` takes an `else` of its own, which runs when the loop was not left by `break`. The parser gives an `else` to the nearest thing that can take it, so it goes to the `for` and the `if` has none. `zig fmt` prints both readings the same way, and both compile.

**What Happened**: merge_gate's file-by-file verify (GitHub #825) ended in

```zig
if (every) for (gates.items, parts.items) |*g, files| {
    ...
} else gates.clearRetainingCapacity();
```

It was meant to throw away a partial answer. It threw away the complete one, and kept the partial one: a verify log that named one of four changed files passed for all four. Two tests saw it, one of them there long before the change (`verify coverage: a changed tools/**/*.zig ... must be verified`).

**Fix**: braces, or two statements:

```zig
if (!every) gates.clearRetainingCapacity();
for (gates.items, 0..) |*g, i| { ... }
```

To look for others: `grep -nE 'if \(.*\) (for|while) \(' src tools -r`, then read what each `else` below belongs to.

**Takeaway**: **Never put a `for` or `while` with an `else` in sight directly under an `if`: brace it.** A check that fails open looks exactly like one that passes, so its test must show a refusal as well as a pass.
