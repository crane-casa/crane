# Architecture: A step that is tried again needs a measure that goes one way

**Date**: 2026-12-27
**Lesson**: Code that builds something, looks at it and builds it again with what it has learned ends only if what it has learned grows, or shrinks, each time; and a later step may take in again what the first left out.

**Why**: A line of text beside floats is as wide as the room beside each float that it reaches down to, and how far down it reaches is known only when it is built (GitHub #1866). So it is built, and where something on it is too high for the room there, it is built again: in less room, or ending before that.

**What Happened**: The first form passed the 46 pages that the browsers had been asked about. Random rounds of floats, pictures and letters of many sizes stood still after some hundred. The line ended before an empty inline box with large letters, as it was told; the next step gives a line the empty boxes that stand where it ends, and this one was back on it. It was too high again, had to end before the same box again, and so on. There was a second way into the same: the place where the line had to end was forgotten when the room was looked at again.

**Fix**: At one place the line has two numbers. How far down it looks for floats only grows, and the piece that it has to end before is only ever an earlier one; both are what they were at first only when the line goes further down, which it can do no more often than there are floats. Each step after the building keeps to them (`@min(self.endOfBoxes(...), without)`).

**Takeaway**: **Before a loop of trying again is written, name what goes one way in it, and hold every step after the trial to that too.** And run the random rounds before believing the pages: an endless loop is on none that somebody thought of.
