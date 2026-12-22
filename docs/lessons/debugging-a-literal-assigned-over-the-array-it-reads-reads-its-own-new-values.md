# Debugging: A Literal Assigned Over the Array It Reads, Reads Its Own New Values

**Date**: 2026-12-21
**Lesson**: `x.pair = .{ new, x.pair[0] };` gives `{ new, new }` in Zig: the literal is built in place, field by field, so its
second value reads what its first has just written.

**Why**: Zig builds an aggregate literal straight into the place it is assigned to (its result location). There is no temporary
copy. A value in the literal that reads the assigned place reads it after the values before it were stored. The compiler says
nothing: the code is legal, and a safe build has no check for it.

**What Happened**: The wrapper cache rebuilds its map only after quiet collection epochs. A change to the rule asked for two of
them in place of one (taken back the same day for what it kept: see the Status line), so the peaks of the last two epochs were kept in an array and moved along with
`self.ended_epoch_peaks = .{ self.epoch_peak, self.ended_epoch_peaks[0] };`. Both slots took the new peak each time. The test
that had found the bug stayed red with exactly the figures it had before the fix (6 rebuilds in 13 young collections), which read
as "the cause is something else". A debugger could not read the fields (lldb has no Zig plugin); the function's disassembly showed
the store to slot 0 come before the load from slot 0.

**Fix**: Move the values one at a time, the oldest first.

```zig
self.ended_epoch_peaks[1] = self.ended_epoch_peaks[0];
self.ended_epoch_peaks[0] = self.epoch_peak;
```

Or read what the literal needs into constants before the assignment.

**Takeaway**: **Never let a literal read the place it is assigned to. When a fix changes nothing at all, not even a figure, first
prove that the fix does what it says (its disassembly, a print) before you give up the cause.**

**Status** (2026-12-21): the two-epoch rule is not in the tree. A page that goes quiet has no second epoch, so it kept its map at
its largest size, up to 1.06 MB. The lesson about the literal stands.
