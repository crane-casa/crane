// Every place where a line may end: the texts stand in a box without width, which ends a line at each. A row is the content, its style and its lines;
// the last column says what a browser has there that is otherwise. (tests/html/sel667_line_ends_test.zig; the figures are Chrome 160's and Firefox
// 162's on Linux, where nothing is said both have them.)
globalThis.lineEndRows = [
  // A hyphen, a dash, a question mark, an ellipsis, a zero width space; and what keeps its two sides together.
  ['well-known what?no', '', 'well-|known|what?|no'],
  ['aa—aa aa–aa aa…aa', '', 'aa|—|aa|aa–|aa|aa…|aa'],
  ['aa\u200Baa aa\u2009aa', '', 'aa\u200B|aa|aa\u2009|aa'],
  ['aa\u00A0aa aa\u2060aa aa\u202Faa aa‑aa', '', 'aa\u00A0aa|aa\u2060aa|aa\u202Faa|aa‑aa'],
  ['“Aa,” (bb) [cc]; dd! ‘ee’', '', '“Aa,”|(bb)|[cc];|dd!|‘ee’'],
  // Numbers, and words with signs in them.
  ['$1,234.50 5% -13 ABCD-1234 10:30', '', '$1,234.50|5%|-13|ABCD-|1234|10:30'],
  ['a!important 23/Jan/2024 a|b C++ a@b.c', '', 'a!important|23/Jan/2024|a|b|C++|a@b.c', 'Firefox ends lines behind "!", "/" and "|"'],
  ['http://a.b/c?d=e&amp;f=g', '', 'http://a.b/c?|d=e&f=g', 'Firefox ends lines behind "/"'],
  ['--flag foo--bar', '', '--flag|foo--|bar', 'Firefox: --|flag; Chrome ends a line between two hyphens too'],
  // Japanese, Chinese and Korean.
  ['日本語。日本語、日本', '', '日|本|語。|日|本|語、|日|本'],
  ['（日本）「日本」『日』【本】', '', '（日|本）|「日|本」|『日』|【本】'],
  ['ニュース', '', 'ニュー|ス', 'Chrome lets a line begin with the sign for a long vowel'],
  ['時々、日本！', '', '時々、|日|本！'],
  ['中文，中文；中文：“中文”。', '', '中|文，|中|文；|中|文：|“中|文”。', 'Firefox ends no line before a quotation mark'],
  ['한국어 한국어', '', '한|국|어|한|국|어'],
  ['日本2024年Crane版', '', '日|本|2024|年|Crane|版'],
  ['100％￥5〜9', '', '100％|￥5〜|9'],
  // A minus sign behind an ideograph, and a tag behind a brace.
  ['日-0 a-0', '', '日-0|a-|0'],
  ['a}&lt;b a!&lt;b', '', 'a}|<b|a!|<b'],
  // word-break.
  ['한국어 日本語。日本', 'word-break: keep-all', '한국어|日本語。|日本'],
  ['ab, (cd) 12.', 'word-break: break-all', 'a|b,|(c|d)|1|2.', 'Firefox lets a line begin with the comma'],
  ['日ab本', 'word-break: break-all', '日|a|b|本'],
  ['a!b c/d {e}f', 'word-break: break-all', 'a!|b|c/|d|{e}|f'],
  ['a/(b) $(c)', 'word-break: break-all', 'a/|(b)|$(c)'],
  ['人々ゝ 人ッ', 'word-break: break-all', '人々ゝ|人|ッ'],
  // line-break, by the language of the text where it says so.
  ['<span lang=ja>ニュース々日…‥</span>', 'line-break: loose', 'ニ|ュ|ー|ス|々|日|…|‥', 'Chrome lets a line end between the two alone'],
  ['<span lang=ja>日〜日</span> <span lang=de>日〜日</span>', 'line-break: normal', '日|〜|日|日〜|日'],
  ['ニュース', 'line-break: normal', 'ニ|ュ|ー|ス'],
  ['<span lang=zh>日・日！</span> <span lang=ko>日・日！</span>', 'line-break: loose', '日|・|日|！|日・|日！', 'Chrome has it for Korean as for Chinese and Japanese'],
  ['<span lang=ja>日・日！ニュース</span>', 'line-break: strict', '日・|日！|ニュー|ス'],
  ['<span lang=ja>日30℃日 ℃a ￥5</span>', 'line-break: loose', '日|30|℃|日|℃a|￥|5', 'Firefox ends no line beside a digit and one of these'],
  ['a.b, cd', 'line-break: anywhere', 'a|.|b|,|c|d'],
  // Through elements, whose own ends are no place for a line.
  ['<b>日本</b>。<i>「</i>日<i>」</i>', '', '日|本。|「日」'],
  ['<b>well-</b>known <b>aa</b>aa', '', 'well-|known|aaaa'],
  ['<span style="white-space: nowrap">日本-日</span>日', '', '日本-日|日'],
  ['日<span style="white-space: nowrap">日本</span>', '', '日|日本'],
  ['日本 well-known', 'white-space: nowrap', '日本 well-known'],
  // A space that collapses into one before it, which wraps nothing, "retains its soft wrap opportunity" (CSS Text 3 4.1.1).
  ['<span style="white-space: nowrap">a b </span> c', '', 'ab|c'],
  // A word that has no room, in several elements: behind each letter whose own element lets it be taken apart.
  ['a<b>b</b><i>c</i>', 'overflow-wrap: anywhere', 'a|b|c'],
  ['<b>aa</b>bb', 'overflow-wrap: break-word', 'a|a|b|b'],
  ['<b style="overflow-wrap: anywhere">aa</b>bb', '', 'a|a|bb', 'Firefox ends the line inside the element alone'],
  ['aa<b style="overflow-wrap: anywhere">bb</b>cc', '', 'aab|b|cc', 'Firefox: aa|b|bcc'],
  // Between two elements that wrap nothing the element around both says so, and in none of them.
  ['<b style="white-space: nowrap">aa aa</b><b style="white-space: nowrap">bb bb</b>', 'overflow-wrap: anywhere', 'aaaa|bbbb', 'Firefox ends no line there'],
  ['<b style="white-space: nowrap"><i>aa</i><i>bb</i></b><b>cc</b>', 'overflow-wrap: anywhere', 'aabb|c|c'],
  // What is one letter for a reader stays whole.
  ['👨‍👩‍👧👍🏽🇯🇵🇫🇷', 'overflow-wrap: anywhere', '👨‍👩‍👧|👍🏽|🇯🇵|🇫🇷'],
];
globalThis.lineEnds = (rows = lineEndRows) => {
  const off = [], range = document.createRange(), box = document.createElement('div'); document.body.append(box);
  for (const [content, style, expected] of rows) {
    const p = document.createElement('p'); p.style.cssText = 'margin: 0; font: 20px/20px "Liberation Sans", Arial, sans-serif; width: 0; ' + style; p.innerHTML = content; box.append(p);
    let found = '', line = null;
    for (const walk = document.createTreeWalker(p, NodeFilter.SHOW_TEXT); walk.nextNode();) {
      const text = walk.currentNode, data = text.data;
      for (let i = 0; i < data.length; i++) {
        const size = data.codePointAt(i) > 0xFFFF ? 2 : 1; range.setStart(text, i); range.setEnd(text, i + size); const rects = range.getClientRects(), c = data.slice(i, i + size); i += size - 1;
        if (c === ' ' && getComputedStyle(p).whiteSpace !== 'nowrap') continue;
        const top = rects.length ? Math.round(rects[rects.length - 1].top) : line; if (line !== null && top > line + 5) found += '|'; line = top; found += c;
      }
    }
    if (found !== expected) off.push(`${content} {${style}}: ${found} for ${expected}`);
  }
  box.remove(); return off.length ? off.join('\n') : 'ok';
};
