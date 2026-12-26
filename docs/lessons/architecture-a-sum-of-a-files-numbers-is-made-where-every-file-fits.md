# Architecture: A sum of a file's numbers is made where every file's fits

**Date**: 2026-12-25
**Lesson**: What reads a stranger's file does its arithmetic in types that hold whatever the file can say, and answers a wrong number with an error: an overflow
that Zig checks ends the process in the build that ships.

**Why**: ReleaseSafe keeps Zig's checks, and a check that fails is a panic: the browser is gone, with every tab. For a mistake of our own that is what we want.
A number out of a font, a picture or an archive is no mistake of ours, and `start + extra` of a `u24` and a `u8` is checked against 24 bits, however large the
variable that takes it. Every read of the font reader was checked against the file's end, by hand and by OTS's rules; the sums of what was read were not looked at.

**What Happened**: A fuzz written for another feature (the advances of a page's own fonts) changed bytes of thirteen fonts and ended with "integer overflow"
after minutes: a character map whose ranges of variation sequences began at 0xFFFFFF. Reading the whole directory for the same shape found eight more ways, some
of which no random byte would have met: a glyph's name of 255 letters (`s += 1 + length` with a `u8`; such a font is sound), a component that is no glyph of the
font, where `loca` goes on beyond what was checked (`end - start`), 4,096 tables in a WOFF and in a WOFF 2.0 (16 times that is a field of 16 bits), and an outline
whose contours have no point. Two more were no overflow at all: a glyph that names itself two hundred times grew a list of what is still to be walked by two
hundred entries at each step, to any size, and a collection of 60,000 names of one face was checked 60,000 times.

**Fix**:

1. The readers hand out a type with room: a field of 24 bits is a `u32` (bytes.zig `u24_`), and the file's header says how reading fails.
2. Read all of a parser once for sums, differences, products, `@intCast` and slices with a start of their own, and for what grows by what a file names. Each find
   gets a file of its own that a test makes (tests/platform/font_files.zig), because a random byte meets few of them.
3. Then the random bytes, over one file of each kind. What is packed is stored unpacked first (a WOFF 2.0 with Brotli's uncompressed blocks): a changed byte of
   packed data only ends the unpacking.
4. The same test runs a million times in ReleaseSafe with a seed of its own before the change is handed in.

**Takeaway**: **A bounds check on every read is half of a parser's safety: the other half is where the numbers it read are added.** Make the sum in a type that
no file can overflow, and let a wrong number be an error of whoever asked.
