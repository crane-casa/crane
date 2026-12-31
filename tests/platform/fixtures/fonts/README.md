# Font fixtures (GitHub #514)

`inter-headline.ttf` is a piece of Inter 4.001, as Google Fonts serves it for Latin (axes `opsz` 14 to 32 and `wght` 100 to 900): the
letters of "Headlines: To AV Type, Today we attempt it. LAYOUT Fast, very Tall Tower" and their kerning. It was cut out with fontTools
4.62.1 (`fontTools.subset`, `layout_features=["kern"]`, no hinting, all names kept). Its `GPOS` goes by the font's axes, which no font of
web-platform-tests does by the size of the text.

Copyright 2016 The Inter Project Authors (https://github.com/rsms/inter). SIL Open Font License, Version 1.1: OFL.txt.

`arabic-sans.ttf`, `arabic-mada.ttf`, `arabic-kufi.ttf` and `arabic-amiri.ttf` (GitHub #1588) are pieces of Noto Sans Arabic 2.012, Mada 1.5,
Reem Kufi 2.000 and Amiri 1.002: the letters of "السلام عليكم ورحمة الله وبركاته" with all the rules that the fonts have for them. They were
cut out with fontTools 4.62.1 (`fontTools.subset`, `layout_features=["*"]`, no hinting), have another name, and no outlines: a text is as wide
in them as in the whole font, and nothing is seen of it.

Copyright 2022 The Noto Project Authors (https://github.com/notofonts/arabic); Copyright 2015-2022 The Mada Project Authors
(https://github.com/aliftype/mada), with Reserved Font Name "Source"; Copyright 2015-2022 The Reem Kufi Project Authors
(https://github.com/aliftype/reem-kufi); Copyright 2010-2022 The Amiri Project Authors (https://github.com/aliftype/amiri). SIL Open Font
License, Version 1.1: OFL.txt.
