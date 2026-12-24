# Debugging: A "no" said of a text is not kept for what is made of it

**Date**: 2026-12-24
**Lesson**: A quick look at a text may answer "maybe" too often, never "no" too often, and a kept "no" has to be the one that was asked of the thing
itself.

**Why**: The same question is asked in two places by two readings: of a sheet's text while it is not parsed, by a search for a word, and of its rules
once they are made, by what each declares. The two agree on everything that the author of the search thought of. An answer that is asked for again each
time forgives the difference; an answer that is kept makes the first reading speak for the second.

**What Happened**: A sheet keeps that none of its rules declares a transition or an animation, so that a change of one rule asks that rule alone (GitHub
#1011). It was asked first when the sheet arrived, before its text was read, and kept that "no" for the rules too. `all: initial` declares
`animation-name` and `transition-property` with every other property, and has neither word in it; `\61nimation-name: x` has the word behind an escape. Two
of the web platform's tests stopped in the check of the bug-finding build, "a sheet that is said to animate nothing does", hours after every unit test
had passed. The same difference stood unseen in the older rule for a style attribute: `element.style.all = 'initial'` and one read of the attribute
stopped the same build.

**Fix**:
1. Keep the answer only where it was asked of the rules (`SheetRecord.keepsAnswers`, src/dom/style/sheet.zig).
2. Make the look at the text say "maybe" for what stands for more than its name: `all` (css.block_text.mayAnimate, which both are asked now).
3. Where a rule is read late and the text has to answer for it (GitHub #1080), a Debug build reads the rule beside it and holds the text's answer to it,
   at each rule of each sheet (`Reader.checkLater`, src/dom/style/sheet_text.zig).
4. The tests ask first and parse then: the order that a page has, and that a test which parses at once never meets.

**Takeaway**: **Before you keep an answer, ask which reading gave it. For a quick reading list what stands for more than it says - a shorthand, an escape,
`all` - and let the check build compare the two on every input, not on the ones you thought of.**
