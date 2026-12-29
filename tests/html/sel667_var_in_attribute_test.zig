//! What `var()` puts into a presentation attribute of a drawing is of a style sheet, where a length has its unit; and in a page in quirks mode it needs none (WPT svg/styling/css-var-on-length-attributes-02.svg,
//! -04.svg and -quirk.html). The attribute's own number is a length in both (SVG 2 4.2).
const Fixture = @import("bind621_page.zig").Fixture;

test "a number that var() puts into a length of a drawing is one in quirks mode alone" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // Chrome 160; Firefox 162 has 0px in both, and Safari 27.3 has 48px in both.
    try fixture.expectOk(
        \\(() => {
        \\  const said = ['<!doctype html>', ''].map((type) => {
        \\    const frame = document.body.appendChild(document.createElement('iframe'));
        \\    const page = frame.contentDocument;
        \\    page.open(); page.write(type + '<style>circle { --radii: 48 }</style><body><svg><circle r="var(--radii)"/><circle r="48"/><circle r="var(--none, 48px)"/></svg>'); page.close();
        \\    return page.compatMode + ' ' + [...page.querySelectorAll('circle')].map((one) => frame.contentWindow.getComputedStyle(one).r).join(' ');
        \\  }).join(' | ');
        \\  return said === 'CSS1Compat 0px 48px 48px | BackCompat 48px 48px 48px' ? 'ok' : said;
        \\})()
    );
}
