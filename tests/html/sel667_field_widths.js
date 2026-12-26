// How wide a text field of `size` 1, 2 and 21 and a text area of `cols` 1, 2 and 20 are without borders and paddings, by their font: Chrome 160's answers on Linux, whose
// fonts the layout measures with (tests/html/sel667_field_widths_test.zig; a browser runs it as it stands). HTML 15.5.3 and 15.5.17: size and cols say how many average
// characters they have room for. Firefox 162 has measures of its own for these fonts: 194 px, not 207, for a text field of 20 characters in 16 px Arial.
globalThis.fieldWidths = () => ({
    '10px Arial': [18, 24, 138, 21, 27, 135],
    '11px Arial': [20, 27, 148, 22, 28, 143],
    '12px Arial': [22, 29, 162, 22, 29, 155],
    '13.3333px Arial': [25, 33, 185, 23, 31, 175],
    '14px Arial': [26, 35, 189, 24, 32, 178],
    '15px Arial': [28, 37, 208, 24, 33, 195],
    '16px Arial': [30, 40, 216, 25, 34, 201],
    '18px Arial': [33, 44, 242, 26, 36, 224],
    '24px Arial': [44, 58, 324, 29, 43, 295],
    '10px "Times New Roman"': [18, 24, 128, 21, 26, 125],
    '11px "Times New Roman"': [20, 27, 141, 22, 28, 136],
    '12px "Times New Roman"': [22, 29, 162, 22, 29, 155],
    '13.3333px "Times New Roman"': [24, 32, 171, 23, 30, 162],
    '14px "Times New Roman"': [26, 34, 186, 23, 31, 175],
    '15px "Times New Roman"': [27, 36, 192, 24, 32, 180],
    '16px "Times New Roman"': [29, 38, 209, 24, 33, 195],
    '18px "Times New Roman"': [33, 43, 233, 25, 35, 215],
    '24px "Times New Roman"': [44, 58, 308, 29, 42, 279],
    '10px "Courier New"': [12, 19, 133, 22, 28, 136],
    '11px "Courier New"': [13, 20, 153, 22, 29, 155],
    '12px "Courier New"': [15, 23, 160, 23, 30, 160],
    '13.3333px "Courier New"': [16, 24, 176, 23, 31, 175],
    '14px "Courier New"': [17, 26, 186, 24, 32, 184],
    '15px "Courier New"': [18, 28, 199, 25, 34, 196],
    '16px "Courier New"': [20, 30, 220, 25, 35, 215],
    '18px "Courier New"': [22, 33, 242, 26, 37, 235],
    '24px "Courier New"': [29, 44, 318, 30, 44, 304],
    '10px monospace': [13, 20, 134, 22, 28, 136],
    '11px monospace': [14, 21, 154, 22, 29, 155],
    '12px monospace': [15, 23, 160, 23, 30, 160],
    '13.3333px monospace': [17, 26, 178, 24, 32, 176],
    '14px monospace': [18, 27, 187, 24, 32, 184],
    '15px monospace': [19, 29, 200, 25, 34, 196],
    '16px monospace': [20, 30, 220, 25, 35, 215],
    '18px monospace': [23, 34, 243, 26, 37, 235],
    '24px monospace': [31, 46, 320, 30, 44, 304],
    '10px "DejaVu Sans"': [28, 34, 130, 21, 26, 117],
    '11px "DejaVu Sans"': [31, 37, 151, 21, 27, 135],
    '12px "DejaVu Sans"': [34, 41, 156, 22, 28, 137],
    '13.3333px "DejaVu Sans"': [38, 45, 178, 22, 29, 155],
    '14px "DejaVu Sans"': [39, 47, 181, 23, 30, 157],
    '15px "DejaVu Sans"': [42, 50, 202, 23, 31, 175],
    '16px "DejaVu Sans"': [45, 54, 208, 24, 32, 178],
    '18px "DejaVu Sans"': [51, 61, 234, 25, 34, 198],
    '24px "DejaVu Sans"': [68, 81, 312, 28, 40, 259],
    // Where the first family is one of some old ones of a Mac, whatever font the list comes to, zeros are counted, and no widest character.
    '13.3333px Helvetica, Arial, sans-serif': [8, 15, 156, 23, 30, 164],
    '14px Helvetica, Arial, sans-serif': [8, 16, 164, 23, 31, 171],
    '16px Helvetica, Arial, sans-serif': [9, 18, 187, 24, 33, 193],
    '13.3333px "Helvetica Neue", Helvetica, Arial': [25, 33, 185, 23, 31, 175],
    '14px "Helvetica Neue", Helvetica, Arial': [26, 35, 189, 24, 32, 178],
    '16px "Helvetica Neue", Helvetica, Arial': [30, 40, 216, 25, 34, 201],
    '13.3333px Times': [7, 14, 140, 22, 29, 149],
    '14px Times': [7, 14, 147, 22, 29, 155],
    '16px Times': [8, 16, 168, 23, 31, 175],
    '13.3333px Courier, monospace': [8, 16, 168, 23, 31, 175],
    '14px Courier, monospace': [9, 17, 177, 24, 32, 184],
    '16px Courier, monospace': [10, 20, 202, 25, 35, 208],
    '13.3333px "Lucida Grande", Arial': [8, 15, 156, 23, 30, 164],
    '14px "Lucida Grande", Arial': [8, 16, 164, 23, 31, 171],
    '16px "Lucida Grande", Arial': [9, 18, 187, 24, 33, 193],
    '13.3333px Geneva, Verdana, Arial': [8, 15, 156, 23, 30, 164],
    '14px Geneva, Verdana, Arial': [8, 16, 164, 23, 31, 171],
    '16px Geneva, Verdana, Arial': [9, 18, 187, 24, 33, 193],
    '13.3333px sans-serif': [25, 33, 185, 23, 31, 175],
    '14px sans-serif': [26, 35, 189, 24, 32, 178],
    '16px sans-serif': [30, 40, 216, 25, 34, 201],
});
globalThis.fieldWidthsSay = () => {
  const width = (font, tag, name, n) => {
    const e = document.createElement(tag);
    e[name] = n; e.style.cssText = `border: 0; padding: 0; font: ${font}`; document.body.append(e);
    const w = e.getBoundingClientRect().width; e.remove(); return Math.round(w * 100) / 100;
  };
  const wrong = [];
  for (const [font, want] of Object.entries(fieldWidths())) {
    const got = [...[1, 2, 21].map((n) => width(font, 'input', 'size', n)), ...[1, 2, 20].map((n) => width(font, 'textarea', 'cols', n))];
    if (got.join() !== want.join()) wrong.push(`${font}: ${got}, not ${want}`);
  }
  return wrong.join('\n') || 'ok';
};
