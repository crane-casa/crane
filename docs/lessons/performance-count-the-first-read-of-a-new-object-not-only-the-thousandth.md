# Performance: Count the first read of a new object, not only the thousandth

**Date**: 2026-12-23
**Lesson**: A loop that reads one object again and again measures the cache in front of the work. Pages make an object and read it once.

**Why**: An attribute whose object is the same one at each read ([SameObject]: `el.classList`, `controller.signal`, `response.headers`) makes
that object at the first read and answers every other one from where it is kept. A counting loop has to run a call a hundred thousand times,
and the easiest way is to keep the receiver: from its second turn on it reads the kept object.

**What Happened**: Lane bind621 had counted 274 calls beside Chrome 160 (GitHub #621), and `el.classList`, `el.dataset`, `controller.signal`
and `response.headers` stood at half of Chrome's instructions, for they had been made answers from the object itself. With the owner made anew
in each turn they cost 20,539 instructions against 2,972, 19,814 against 2,857, 20,235 against 4,318 and 24,677 against 6,811 (GitHub #945,
#950). Nobody had seen it in three weeks of work on the same calls: no row of the suite makes the owner, either.

**Fix**: A row for the first read beside the row for the later ones: `document.createElement('div').classList`, with
`document.createElement('div')` alone counted too, so that the difference says what the read costs, the end of both objects included.

**Takeaway**: **For each call of a table write down what a page does before it. Where a page makes the receiver for that one call, the row
makes it too.**
