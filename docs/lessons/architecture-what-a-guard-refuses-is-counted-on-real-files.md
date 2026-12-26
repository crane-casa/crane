# Architecture: What a guard refuses is counted on real files

**Date**: 2026-12-25
**Lesson**: A check that refuses a stranger's file is right about the damaged ones by its tests. Whether it lets the honest ones through is only known when many real files have gone past it, and somebody has counted.

**Why**: A guard is written against the input that it is to stop, and its tests have that input and a few plain files. What it says of the thousandth honest file nobody asks. A picture that is refused is no crash: it has its size, `load` fires, and nothing is drawn.

**What Happened**: Before NanoSVG's rasterizer stood a check of each edge: its numbers, and its slope, which the rasterizer makes an int of. A drawing with one edge that rises two millionths of a pixel in ten has a slope that no int holds, and was refused as a whole. Such edges are common: rounding makes them of level lines. When the pictures of a new reader were compared with the old one's, to show that nothing had changed, 50 of 2,155 had changed: from nothing to the picture. 32 were from the start pages of 43 sites, among them logos of Hacker News, the BBC, the IRS and Chase. The slope of such an edge is not even used: it crosses one line of the raster at most.

**Fix**: Run every guard over a collection of real files (`damaged_pictures --say=1 <dir>` says of each picture what it is, its size and a hash of its pixels) and look at each that it refuses, before it is merged and after each change of it. Where a number is out of range, ask first whether anything reads it.

**Takeaway**: **A guard has two error rates. Tests of bad input measure one; only a count over real files measures the other.**
