# Spec Compliance: A standard's own test file comes in with its table

**Date**: 2026-12-26
**Lesson**: Where a standard ships data and a test file beside it, a generator makes both the table and the test from them, and the implementation's first test is that file, whole.

**Why**: The words of a text (UAX #29) were found by classes written down by hand, about sixty ranges, and by rules of which three were short of a part. Tests asked for the words that their author thought of, and those were right.

**What Happened**: A double click on a word took the full stop behind it too: WB6 and WB12 look at the letter behind the mark, and the code did not look. An accent that is a character of its own ended a word, for WB4 was left out. Both were found by a rehearsal of what people do, a year after the code. WordBreakTest.txt, which Unicode ships beside the data, has a row for each: 1,540 of its rows are a test now.

**Fix**: A tool in tools/unicode/ reads the standard's files at one version and writes the table (three steps, 12 KB) and the rows; the test walks the rows. What the browsers' library changes in the standard (CLDR and ICU: the colon, Hangul) stands in the tool by name, and the rows that it changes are left out by that name, not one by one. Count the instructions per character on long texts in five scripts beside the old code: a table by steps is cheaper than a search in ranges (English 333 to 86, Hindi 713 to 203).

**Takeaway**: **Before you write a rule of Unicode's by hand, look for the test file that lies beside its data.**
