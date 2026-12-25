# Testing: Ask for the very middle, where a client clicks

**Date**: 2026-12-24
**Lesson**: A rule that takes the nearer of two sides needs a row for the point that is as near to both: a driver's click is always at the exact middle of its element.

**Why**: Random points and a person's mouse never meet the exact middle, so a test made of those leaves the tie undecided. A driver takes the element's rectangle and halves it: for it the tie is the usual case.

**What Happened**: A press goes to the nearer edge of a letter or of an image (GitHub #1143). Three hundred random pages and two probes had points like 13, 28.9 and 55.9, and agreed with both browsers. The platform's own test for video elements asks at `offsetLeft + offsetWidth / 2`. There Crane said behind the image, and Chrome and Firefox both say before it. For a letter the two browsers differ at its middle, behind it in Chrome and before it in Firefox, and nothing had asked for that either.

**Fix**: Ask each browser for the middle itself and for a tenth of a pixel to each side of it, with lengths that a float halves exactly (letters of 10, an image of 40), and put the three points into the test (`src/platform/kit/html_layout/page_text_test.zig`).

**Takeaway**: **Where a rule compares two distances, a driver's click is the tie: pin it.**
