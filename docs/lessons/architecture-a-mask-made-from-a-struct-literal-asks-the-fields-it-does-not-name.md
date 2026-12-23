# Architecture: A mask made from a struct literal asks the fields it does not name

**Date**: 2026-12-22
**Lesson**: `@bitCast(RcFlags{ .destroying = true })` is not the bit of `destroying`: it holds every field's default too, and one of them, `creator`, is `true` by default.

**Why**: A packed struct of flags has defaults for a NEW OBJECT, and a mask is another thing written with the same type. A field whose default is `true` is then asked by every mask that does not name it.

**What Happened**: Lane node650 (GitHub #650) joined five questions about a node's flag bytes into one read and one comparison. The mask for one byte was written as the literal with the one field it was about. Every node still holding the reference it was born with failed the comparison and took the slow way. The result stayed right, so nothing a page can see was wrong. A Debug build's check, which asks each flag by its name beside the short question, stopped 342 tests with one line. Without it the only sign would have been a benchmark that did not improve, and the console for that benchmark was already being built.

**Fix**: Name the fields whose default is not zero (`RcFlags{ .destroying = true, .creator = false }`), or start the mask from `std.mem.zeroes(Flags)` and set the field. Beside every question that joins several, keep the spelled-out one in a Debug assertion.

**Takeaway**: **A packed struct's defaults describe a new object, not an empty mask. A joined question is checked against the separate ones in Debug, because its mistakes are only slow.**
