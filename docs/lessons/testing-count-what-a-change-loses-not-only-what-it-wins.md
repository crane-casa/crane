# Testing: Count What a Change Loses, Not Only What It Wins

**Date**: 2026-12-26
**Lesson**: A change of how files are read goes through every real file at hand, with the program as it ships and with the new one, and both answers stand beside Chrome's, Firefox's and Safari's. What was right before and is not right after is counted, and nothing of it goes in.

**Why**: A gain is seen, because it is what the work is about. A loss is in some other file, one that nobody opens because it was right. The old program may have been right for a wrong reason, and a rule that is right by the book then takes something away.

**What Happened**: SVG pictures were read anew in one batch (GitHub #1566, #1574, #1575). 2,206 real drawings were at hand. They had been compared with Chrome alone, and the ones farthest from Chrome had been opened one by one, until the rest had reasons of its own. That made two mistakes at once: one browser cannot say whether its answer is the web's, and a drawing that was right is never among the far ones. The batch was ready to go in when one of its drawings was found to differ between two of its own states. So all 2,206 were asked of the three browsers and counted before and after. Of 423 drawings of real sites 50 more were right, and one was gone: a company's logo that stands in a `symbol` which a `use` shows. Crane has no `use`, and its library draws what it does not know where it stands, so the logo had been there by luck. "What stands in a symbol is not drawn" is right by the book, and made it disappear. Five test drawings had gone the same way. The first count did not even show the logo, for its height was one pixel more than in the browsers, and other sizes had been left out of the comparison.

**Fix**:

1. Keep a program of the code that ships beside the new one, and let both say of every file what they make of it (`damaged_pictures --say=2` gives a drawing's size and the mean colors of 64 fields).
2. Ask Chrome, Firefox and Safari for the same files, each drawn at a size that is given, for without one they differ. Right is what is as near to two of them as they are to each other.
3. Write four numbers: right before, right after, won, lost. Open every lost file.
4. Compare what two answers have in common, also where something else differs, as their size. What is left out of a comparison is where the loss is.
5. Before a rule that is right by the book takes something away, ask what lives on the old mistake. Here a symbol that something names is drawn as before until there is a `use`.

**Takeaway**: **"Right before and wrong after" is the number that stops a change, and it has to be asked for: nobody opens a file that was right.**
