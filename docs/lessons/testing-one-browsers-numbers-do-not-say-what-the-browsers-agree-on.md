# Testing: One browser's numbers do not say what the browsers agree on

**Date**: 2026-12-26
**Lesson**: Rows that hold one browser's numbers make Crane that browser, its slips with it, and say nothing of where the browsers agree. Ask Chrome, Firefox and Safari the same pages, and sort these by who stands with whom before a rule is written.

**Why**: One browser is easy to ask for ten thousand pages, and a list that shrinks from day to day looks like progress. It cannot tell three things from one another: what each engine does because the text says it, what each does in its own way because the text leaves it open, and what one of them does alone. For the last two its number is no more right than another's.

**What Happened**: Columns were laid out against 9,000 pages with Chrome's boxes until all but 5 % were alike. Then Firefox and Safari were asked the same pages. The three agree on 1,958 of them, and Crane was elsewhere on 48. On 540 Firefox and Safari agree against Chrome, and Crane stood with Chrome on nearly all. Each kind of these was read against the text. For most the text is on Chrome's side: `orphans` and `widows` of 2, breaks asked for at the items of a flex container. But where it speaks of the margins above a break that is asked for it is on the side of the other two, and a float's margin counted twice in Chrome alone. In a grid the same question found a box that lay over its neighbour in Chrome and Crane, and took its clicks, where the text and the other two had none.

**Fix**: `ask3.py` in the lane's tools asks the three for a list of pages; a table counts where all three agree and Crane does not, where two stand against the third, and with whom Crane goes. The first kind is a fault of ours. The second kind is judged one rule at a time: what does the text say, and what is better for a page? Each test says of how many of its pages the three are alike, and a row whose number is not the usual browser's says whose it is.

**Takeaway**: **Ask all three from the first day. Where they agree and Crane does not, repair it; where they do not, let the text and the page decide, not the browser that was easiest to ask.**
