# Performance: A question that is nearly always "no" is answered by what is there

**Date**: 2026-12-25
**Lesson**: Where every element of a kind is asked whether something rare is going on, look first whether anything exists that it could be going on in, before you
make anything to find out.

**Why**: Crane makes a style when somebody asks for it. A question about a style therefore has a price that its text does not show: `resolvedStyle(select, "picker")`
reads like a look and is a cascade of its own, 52,000 instructions.

**What Happened**: With #1523 the picker of a select stays for as long as it fades out. The layout has to know that, so it asked of each closed select whether its
picker is still leaving, and the answer read the picker's style. A page with 150 closed selects had 150 styles made that nobody wanted: 7 % more instructions for
the whole page. All tests passed and no web test noticed; the count of the page's instructions before and after did.

**Fix**: What was never shown cannot be leaving. A picker that has no style yet, and on which no effect runs, was never shown, and both are known by a look at what
is there. The page costs what it did before (106.7 and 106.9 million). A test holds that no style of a picker is there after the layout of closed selects.

**Takeaway**: **For each new question that a layout or a frame asks of many elements, count a page that has 150 of them and none of the thing itself.** The
difference must be nothing.
