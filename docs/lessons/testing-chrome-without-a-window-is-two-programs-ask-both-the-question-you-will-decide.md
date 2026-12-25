# Testing: Chrome without a window is two programs; ask both the question you will decide

**Date**: 2026-12-24
**Lesson**: "Headless Chrome does X" names no program. `chrome --headless=new` is the whole browser; `chrome-headless-shell` is a smaller one that Playwright starts by itself. Ask both, and ask for the behaviour that is to be decided, not for one that it seems to follow from.

**Why**: The shell has no browser around the page, so whatever Chrome's browser side does - asking for a page's icon is one - is missing from it. An answer about one of the two is wrong about the other, and both answers get written down as "Chrome".

**What Happened**: An issue (GitHub #572) said that headless Chrome asks for no icon, so an icon must not hold back a page's network idleness. A later look at Chrome 159 found that it does ask for one, and the work was handed on as "as in Chrome, the request must not count". Nobody had asked whether it counts. It does: for an icon that takes 4 s Chrome 160 said networkIdle after 4.7 s, and the headless shell of the same version after 1.0 s. The change was right all the same, on its merits, but its reason was not, and it was a departure from Chrome that needed a ruling.

**Fix**:
1. Take both programs of one version from Chrome for Testing (`chrome-linux64.zip`, `chrome-headless-shell-linux64.zip`).
2. Serve the page that makes the decision visible: here an icon that answers after 4 s, beside an image that does.
3. Write the version and the program beside each answer.

**Takeaway**: **Measure the sentence that the change will rest on, in every program that the word "Chrome" may mean.**
