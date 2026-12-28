# Testing: What an encoder writes is not what a decoder reads

**Date**: 2026-12-27
**Lesson**: Random data packed by the format's own encoder, and the same damaged, leaves most of what the format allows untried. A generator that writes the format's heads itself and lets chance follow tries it.

**Why**: An encoder has habits: it never puts words of a dictionary one after another, or uses a code of one symbol where two would do. Damage changes a bit here and there, and is most often seen at once. So millions of inputs go the same few ways through a decoder.

**What Happened**: A decoder of Brotli in Zig (GitHub #2012) agreed with Google's on a million streams of Google's encoder and four million damaged ones. Then one of the next million ended the program at a bounds check: a word of the dictionary written behind another one, at the end of the window. Streams with heads that have everything the format allows, whose commands are bits by chance, found the same fault, put back, once in 240,000. With a third of them made nearly only of such words, each run of 30,000 found it.

**Fix**: Where codes are complete, any bits are a valid stream: write a valid head by hand (types of blocks, trees, maps, codes) and fill the rest from the random generator. Compare with the other decoder whole and in pieces. Then put the known fault back, count how often it is found, and move the choices until it is found often.

**Takeaway**: **Fuzz a decoder with streams that no encoder would write. Where every bit pattern means something, chance is the best author of the body, and your own code of the head.**
