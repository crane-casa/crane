# Testing: Both sides of a count run the same loop

**Date**: 2026-12-23
**Lesson**: A two-point count takes a process's start out, and not its warm-up: count both browsers at the same loop lengths.

**Why**: A loop of 20,000 calls runs in V8's interpreter, then in its first compiler's code, then in its last one's. The difference between
the counts of 20,000 and of 120,000 calls still holds that warm-up, about 100 instructions a call for a call that costs 100 in the end.

**What Happened**: Lane bind621's table of 274 calls beside Chrome 160 counted Crane between 20,000 and 120,000 calls and Chrome between
120,000 and 720,000, because Chrome's own noise needed the longer loop. `response.status` read 210 against 108, `event.isTrusted` 226 against
134: twice the price, and the trace of the same call showed 104 and 134 instructions. 122 rows were above Chrome in that table; at the same
lengths 90 are. Every table of the lane before that one had been judged by the unequal lengths.

**Fix**: The script's default gives Chrome the lengths Crane has, both long enough for the noisier of the two.

**The other side of it**: too short is as wrong as unequal. Chrome's processes differ by some hundred million instructions from one start to
the next, whatever the page does. Between 20,000 and 120,000 calls that is a thousand instructions a call: `createElementNS()` of an SVG
element read 732 (from -352 to 1,815, the range the table itself printed) and was filed as ten times Chrome's cost; between 200,000 and
1,200,000 calls it is 2,817, and Crane 2.7 times that (GitHub #926). Look at the range beside a figure before the figure: where it is as
wide as the figure, the loop is ten times too short.

**Takeaway**: **When a counted call costs more than its traced one, the count holds something that is not the call. Trace one row of a table
before the table is believed.**
