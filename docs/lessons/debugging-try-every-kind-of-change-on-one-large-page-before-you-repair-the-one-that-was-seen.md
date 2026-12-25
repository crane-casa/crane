# Debugging: Try every kind of change on one large page before you repair the one that was seen

**Date**: 2026-12-25
**Lesson**: A page of 20,000 plain elements on which one thing is changed and read again tells in a minute which kinds of change have everything done again; the one that a real page met is seldom the only one.

**Why**: Code that answers "I do not know this change" with "then everything is another" is right and silent. Each such answer costs as much as the page is large, so on the small pages of tests and benchmarks it costs nothing that anybody would see. A real page shows one of them, by the chance of what it does.

**What Happened**: A cookie banner's `<legend>` had every style of rottentomatoes.com's page made again (GitHub #1408). The repair for that alone would have been twenty lines. A page with some sixty changes, each made, measured, undone and measured again, had three more: an `<option>` that comes, another text in it, and a child of a `<slot>`, 745 million instructions each where Chrome 160 took less than 4. With one more rule in the page, `input:invalid`, as Bootstrap's sheet has it, eighteen others joined them, `button.disabled = true` among them. And the code that these led to named two that the page did not have: what comes to a `<datalist>` and to an `<optgroup>`.

**Fix**: One page, with the change in its address, so that a script goes through all of them and prints the cost of a round (one run with 10 rounds less one with none):

```js
const cases = { legend: () => { const e = document.createElement('legend'); set.append(e); read(); e.remove(); read(); }, ... };
```

Run it once more with a rule of each kind that the code asks its sheets for: what it does for such a page is another path. The rows that cost as much as the page are one issue, with the table in it, and the test counts the work of each.

**Takeaway**: **When one change turns out to redo everything, the question is not why this one does but which do: ask them all at once, on a page that is large enough to show it.**
