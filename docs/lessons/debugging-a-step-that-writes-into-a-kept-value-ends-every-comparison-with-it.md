# Debugging: A step that writes into a kept value ends every comparison with it

**Date**: 2026-12-22
**Lesson**: Code that answers "nothing changed" compares a new value with the one it kept. A step that changes one field of the kept value, for a reason of its own, makes the next comparison answer for another question. The step must also say that what others read from the value is unknown.

**Why**: The writer and the comparison are far apart, and each is right by itself. The answer is wrong only when the new value happens to agree with what the writer wrote.

**What Happened**: The style engine keeps an element's last computed style with a bit that says whether the element was rendered. DOM removal clears the bit, so that no transition starts from a style that is not shown any more. The same bit is part of the comparison that tells the layout whether an element changed, because an element that is not rendered has no `::before` and no `::after` box. An element moved under one with `display: none` was rendered, then cleared, then resolved as not rendered: "nothing changed", though its boxes had to go. The answer had been wrong since the comparison was written (#637) and had no effect, because the level the element left was always made again before anybody asked. #824 made the layout ask first, and the script fuzz of `tests/html` stopped in a Debug build for one seed in fifty.

**Fix**:

1. Look at every place that writes a field of the kept value, not only at the place that compares. Here there was one: `ElementStyle.markRemoved`.
2. In that place, mark what the other reader knows as unknown (`self.layout = .{ .state = self.layout.state }`), as the place that drops the whole value does.
3. When a wrong answer had no effect until now, look for the order that hid it, and write the small page by that order: the removal is reported first, and a second element of the same level is restyled, so that the level's reports are read before its boxes are made again.
4. Run the random comparison with 200 seeds, not with the one seed that failed: the same defect stood behind each of the four seeds that failed, and only the runs together say so.

**Takeaway**: **A kept value that two readers compare with is not yours to edit. Clear a field of it, and tell the other reader that it knows nothing.**
