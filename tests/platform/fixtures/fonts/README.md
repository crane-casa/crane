# Font fixtures (GitHub #514)

`inter-headline.ttf` is a piece of Inter 4.001, as Google Fonts serves it for Latin (axes `opsz` 14 to 32 and `wght` 100 to 900): the
letters of "Headlines: To AV Type, Today we attempt it. LAYOUT Fast, very Tall Tower" and their kerning. It was cut out with fontTools
4.62.1 (`fontTools.subset`, `layout_features=["kern"]`, no hinting, all names kept). Its `GPOS` goes by the font's axes, which no font of
web-platform-tests does by the size of the text.

Copyright 2016 The Inter Project Authors (https://github.com/rsms/inter). SIL Open Font License, Version 1.1: OFL.txt.
