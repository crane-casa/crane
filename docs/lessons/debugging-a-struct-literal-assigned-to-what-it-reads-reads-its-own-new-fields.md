# Debugging: A Struct Literal Assigned To What It Reads Reads Its Own New Fields

**Date**: 2026-12-27
**Lesson**: `p.* = .{ .x = a * p.x + b * p.y, .y = c * p.x + d * p.y }` computes `y` from the new `x`: Zig writes each field of the literal in its place as soon as it is known.

**Why**: The place that is assigned to is the literal's own memory (result location semantics), so the first field is written before the second one is computed. An array literal
(`p = .{ p[1], p[0] }`) does the same. A move or a scale each of whose fields reads only itself is right by luck, and so are most transforms.

**What Happened**: The parts of a TrueType letter that are turned were drawn wrong (GitHub #717): 24 letters of 201,000, the plus sign of one font among them. The same line had been written
twice in a day, for the points of `glyf` and for the matrix of `CFF`. The unit tests had parts that were moved and scaled; the comparison with another reader over whole fonts found it.

**Fix**: Compute into constants first, or copy what is read:

```zig
const x = m[0] * dot.x + m[2] * dot.y;
const y = m[1] * dot.x + m[3] * dot.y;
dot.x = x;
dot.y = y;
```

**Takeaway**: **Never let a literal read the place that it is assigned to: take a copy first. A test of a transform turns something, because moving and scaling cannot tell.**

**Status**: 2026-12-28, met again twice in one night, in code that was written after this lesson: `Origin.edges` of the layout kit (a box among vertical lines clipped away all that was in it) and `gaps.zig` (a rule between
columns that began in the wrong piece). Both are of the form `x = .{ .a = f(x.b), .b = g(x.a) }` on one line, which a search of `src/` finds; no other was left then.
