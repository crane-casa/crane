# Architecture: What is merged over all rules is as wide as the widest of them

**Date**: 2026-12-27
**Lesson**: An answer that is kept once for everybody who may ask, made by adding up what each of them needs, is right and as wide as the widest of them. Keep it for each question.

**Why**: Adding up never gives a wrong style: whatever one rule needs is in the sum. So no test fails, and a small page shows nothing, where one rule is all there is. A large page has hundreds, and among them one that asks for a place, one whose subject names nothing and one that every element is asked for. Each is cheap by itself. Their sum is the whole page.

**What Happened**: What a change may reach by a `:has()` was one relation, one list of subjects and one mark on the elements for all rules of a page (GitHub #1929). On the start page of a news site, with 318 such selectors, an empty `div` in the body restyled 8,285 elements, and none of the 318 was about a `div` there. Without them it restyled one. Three of them were enough: one that every element is asked for, one with a `div` in it, one whose subject names nothing.

**Fix**: Each argument of a `:has()` has its own record (`invalidation.Argument`): who is asked for it, what it is for, and how far from there it looks. A name knows the arguments that it is in, as one bit each. What had been planned, a mark on each element for each argument that it was asked for, was not needed: the names in the compound that asks say who can be asked, and they are in the sheet.

**Takeaway**: **Measure an invalidation on a page with all of its rules, and take rules out until it is cheap. Where the last few that are left have nothing to do with one another, something is added up that should be kept apart.**
