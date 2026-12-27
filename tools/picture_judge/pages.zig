//! The made pages: one feature of CSS or HTML each, as small as it can be, so that a page that is off says what is.
//!
//! A group has a body with something in it that is named `t`, a style for all of its pages, and cases: what each says of `#t`. Every page has fonts of its own beside it
//! (`fonts`), so that a letter is the same one in every browser on every system, and one picture, `picture.png`.

const std = @import("std");
const Picture = @import("picture.zig").Picture;
const Allocator = std.mem.Allocator;

/// Beside the pages: the fonts that Crane's layout measures with.
pub const fonts = [_][]const u8{ "LiberationSans-Regular.ttf", "LiberationSans-Bold.ttf", "LiberationSans-Italic.ttf", "LiberationSerif-Regular.ttf", "LiberationMono-Regular.ttf" };

pub const Page = struct { name: []const u8, text: []const u8 };

const Group = struct {
    name: []const u8,
    body: []const u8 = "<div id=t></div>",
    style: []const u8 = "",
    cases: []const [2][]const u8,
};

const box = "#t { width: 200px; height: 120px; margin: 20px }";
const words = "<div id=t>Quick wafting zephyrs vex bold Jim: 0123456789</div>";

const groups = [_]Group{
    .{ .name = "background", .style = box, .cases = &.{
        .{ "color", "background: #369" },
        .{ "alpha", "background: rgb(255 0 0 / 0.4)" },
        .{ "oklch", "background: oklch(70% 0.15 150)" },
        .{ "color-mix", "background: color-mix(in srgb, red, blue 30%)" },
        .{ "picture", "background: url(picture.png)" },
        .{ "picture-once", "background: url(picture.png) no-repeat" },
        .{ "picture-right", "background: url(picture.png) no-repeat right 10px bottom 5px" },
        .{ "picture-percent", "background: url(picture.png) no-repeat 30% 70%" },
        .{ "picture-across", "background: url(picture.png) repeat-x 0 20px" },
        .{ "picture-space", "background: url(picture.png) space" },
        .{ "picture-round", "background: url(picture.png) round" },
        .{ "picture-cover", "background: url(picture.png) center / cover" },
        .{ "picture-contain", "background: url(picture.png) center / contain no-repeat" },
        .{ "picture-size", "background: url(picture.png) 0 0 / 25px 15px" },
        .{ "picture-half", "background: url(picture.png) 0 0 / 50% auto no-repeat" },
        .{ "picture-pixels", "background: url(picture.png) 0 0 / 200px 120px; image-rendering: pixelated" },
        .{ "two", "background: url(picture.png) no-repeat 10px 10px, linear-gradient(gold, tomato)" },
        .{ "origin", "background: url(picture.png) no-repeat content-box #ddd; padding: 20px; border: 5px solid #0008" },
        .{ "clip-padding", "background: #08f; background-clip: padding-box; border: 10px dashed #0006" },
        .{ "clip-content", "background: #08f; background-clip: content-box; padding: 15px; border: 1px solid" },
        .{ "under-border", "background: url(picture.png); border: 12px solid #f008" },
        .{ "blend", "background: linear-gradient(90deg, red, blue), url(picture.png); background-blend-mode: multiply" },
    } },
    .{ .name = "gradient", .style = box, .cases = &.{
        .{ "down", "background: linear-gradient(red, blue)" },
        .{ "right", "background: linear-gradient(to right, #000, #fff)" },
        .{ "corner", "background: linear-gradient(to bottom right, lime, navy)" },
        .{ "angle", "background: linear-gradient(30deg, orange, purple)" },
        .{ "stops", "background: linear-gradient(90deg, red 10%, yellow 30%, green 30%, blue 90%)" },
        .{ "hard", "background: linear-gradient(45deg, #333 50%, #ccc 50%)" },
        .{ "clear", "background: linear-gradient(90deg, red, transparent)" },
        .{ "repeating", "background: repeating-linear-gradient(45deg, #fc0 0 10px, #333 10px 20px)" },
        .{ "tiled", "background: linear-gradient(red, blue) 0 0 / 20px 20px" },
        .{ "oklab", "background: linear-gradient(90deg in oklab, blue, yellow)" },
        .{ "oklch-longer", "background: linear-gradient(90deg in oklch longer hue, red, blue)" },
        .{ "radial", "background: radial-gradient(yellow, green)" },
        .{ "radial-circle", "background: radial-gradient(circle at 50px 40px, white, black 80px)" },
        .{ "radial-closest", "background: radial-gradient(closest-side at 30% 60%, red, blue)" },
        .{ "radial-ellipse", "background: radial-gradient(80px 30px at center, red 50%, white 50%)" },
        .{ "radial-repeating", "background: repeating-radial-gradient(circle, #08c 0 8px, #fff 8px 16px)" },
        .{ "conic", "background: conic-gradient(red, yellow, lime, aqua, blue, magenta, red)" },
        .{ "conic-from", "background: conic-gradient(from 45deg at 25% 50%, black, white)" },
        .{ "conic-pie", "background: conic-gradient(tomato 0 30%, gold 0 70%, teal 0)" },
        .{ "conic-board", "background: conic-gradient(#000 25%, #fff 0 50%, #000 0 75%, #fff 0) 0 0 / 40px 40px" },
    } },
    .{ .name = "border", .style = box ++ " #t { background: #eee }", .cases = &.{
        .{ "solid", "border: 5px solid #c00" },
        .{ "hair", "border: 1px solid #000" },
        .{ "third", "border: 0.4px solid #000" },
        .{ "four", "border: solid; border-width: 20px 15px 10px 5px; border-color: red green blue orange" },
        .{ "one", "border-bottom: 8px solid teal" },
        .{ "two-sides", "border-top: 20px solid red; border-left: 40px solid blue" },
        .{ "alpha", "border: 15px solid rgb(0 0 255 / 0.4)" },
        .{ "dashed", "border: 4px dashed #000" },
        .{ "dashed-thin", "border: 1px dashed #000" },
        .{ "dotted", "border: 6px dotted #06c" },
        .{ "dotted-thin", "border: 1px dotted #000" },
        .{ "double", "border: 9px double #000" },
        .{ "groove", "border: 12px groove #69c" },
        .{ "ridge", "border: 12px ridge #69c" },
        .{ "inset", "border: 12px inset #69c" },
        .{ "outset", "border: 12px outset #69c" },
        .{ "round", "border: 5px solid #060; border-radius: 20px" },
        .{ "round-four", "border: 5px solid #060; border-radius: 10px 40px 0 80px" },
        .{ "round-ellipse", "border: 5px solid #060; border-radius: 80px / 30px" },
        .{ "round-all", "border: 10px solid #060; border-radius: 50%" },
        .{ "round-large", "border-radius: 500px" },
        .{ "round-sides", "border: solid; border-width: 20px 5px; border-color: red blue; border-radius: 40px" },
        .{ "round-dashed", "border: 5px dashed #000; border-radius: 30px" },
        .{ "round-clips", "border: 5px solid #060; border-radius: 40px; background: url(picture.png)" },
        .{ "picture", "border: 15px solid; border-image: url(picture.png) 10 stretch" },
        .{ "picture-round", "border: 15px solid; border-image: url(picture.png) 10 fill round" },
        .{ "picture-gradient", "border: 15px solid; border-image: linear-gradient(red, blue) 1" },
        .{ "triangle", "width: 0; height: 0; background: none; border: 60px solid transparent; border-bottom-color: #c0c" },
    } },
    .{ .name = "outline", .style = box ++ " #t { background: #eee }", .cases = &.{
        .{ "solid", "outline: 5px solid #c00" },
        .{ "offset", "outline: 3px solid #00c; outline-offset: 10px" },
        .{ "inside", "outline: 3px solid #00c; outline-offset: -15px" },
        .{ "dashed", "outline: 4px dashed #000" },
        .{ "round", "outline: 4px solid #090; border-radius: 30px" },
        .{ "auto", "outline: auto" },
        .{ "auto-color", "outline: auto #c00; border-radius: 20px" },
        .{ "auto-offset", "outline: auto; outline-offset: 5px; border: 1px solid #888" },
    } },
    .{ .name = "shadow", .style = box ++ " #t { background: #fff }", .cases = &.{
        .{ "sharp", "box-shadow: 10px 10px #0008" },
        .{ "soft", "box-shadow: 0 4px 20px #000" },
        .{ "spread", "box-shadow: 0 0 10px 10px #08f" },
        .{ "smaller", "box-shadow: 0 25px 10px -10px #000" },
        .{ "round", "box-shadow: 5px 5px 15px #000; border-radius: 30px" },
        .{ "inset", "box-shadow: inset 5px 5px 15px #c00" },
        .{ "inset-round", "box-shadow: inset 0 0 0 8px #0a0; border-radius: 30px" },
        .{ "three", "box-shadow: 0 0 0 4px red, 0 0 0 8px gold, 0 0 0 12px green" },
        .{ "clear-box", "background: none; box-shadow: 10px 10px 10px #000" },
        .{ "text", "box-shadow: none; font: 40px sans; text-shadow: 3px 3px 4px #00f" },
    } },
    .{ .name = "text", .body = words, .style = "#t { margin: 20px; width: 400px; font-size: 20px }", .cases = &.{
        .{ "sans", "" },
        .{ "serif", "font-family: serif" },
        .{ "mono", "font-family: mono" },
        .{ "bold", "font-weight: bold" },
        .{ "italic", "font-style: italic" },
        .{ "made-bold", "font-family: serif; font-weight: bold" },
        .{ "made-italic", "font-family: serif; font-style: italic" },
        .{ "small", "font-size: 9px" },
        .{ "large", "font-size: 90px; line-height: 1" },
        .{ "fraction", "font-size: 17.3px" },
        .{ "color", "color: #c60" },
        .{ "alpha", "color: rgb(0 0 0 / 0.4)" },
        .{ "on-dark", "color: #fff; background: #222" },
        .{ "spacing", "letter-spacing: 3px; word-spacing: 10px" },
        .{ "closer", "letter-spacing: -1.5px" },
        .{ "capitals", "text-transform: uppercase" },
        .{ "small-capitals", "font-variant-caps: small-caps" },
        .{ "center", "text-align: center" },
        .{ "right", "text-align: right" },
        .{ "justify", "text-align: justify; width: 220px" },
        .{ "indent", "text-indent: 50px; width: 220px" },
        .{ "line-height", "line-height: 2; width: 220px" },
        .{ "cut", "white-space: nowrap; overflow: hidden; text-overflow: ellipsis; width: 220px" },
        .{ "clamp", "display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; overflow: hidden; width: 160px" },
        .{ "underline", "text-decoration: underline" },
        .{ "underline-red", "text-decoration: underline 3px red; text-underline-offset: 5px" },
        .{ "underline-skips", "text-decoration: underline; font-size: 40px" },
        .{ "underline-through", "text-decoration: underline; text-decoration-skip-ink: none; font-size: 40px" },
        .{ "overline", "text-decoration: overline" },
        .{ "struck", "text-decoration: line-through" },
        .{ "wavy", "text-decoration: underline wavy #06c" },
        .{ "dotted", "text-decoration: underline dotted 3px" },
        .{ "dashed", "text-decoration: underline dashed" },
        .{ "double", "text-decoration: underline double" },
        .{ "stroke", "-webkit-text-stroke: 1px red; font-size: 50px; color: transparent" },
        .{ "gradient", "background: linear-gradient(90deg, red, blue); background-clip: text; color: transparent; font-size: 40px" },
        .{ "emphasis", "text-emphasis: filled circle red; line-height: 2" },
        .{ "vertical", "writing-mode: vertical-rl; height: 200px" },
        .{ "first-letter", "} #t::first-letter { font-size: 60px; float: left; color: #c00; line-height: 1" },
        .{ "first-line", "width: 220px } #t::first-line { color: #c00; font-weight: bold" },
        .{ "before", "} #t::before { content: '\\2192 ' ; color: #090" },
        .{ "selection-none", "user-select: none" },
    } },
    .{ .name = "inline", .body = "<div id=t>one <b>two</b> <i>three</i> <span>four five six seven eight</span> <a href=#>nine</a> <sub>ten</sub> <sup>eleven</sup> <code>twelve</code> <mark>thirteen</mark></div>", .style = "#t { margin: 20px; width: 260px; font-size: 18px }", .cases = &.{
        .{ "plain", "" },
        .{ "box", "} span { border: 2px solid red; padding: 2px 6px; background: #fec" },
        .{ "round", "} span { border: 2px solid red; border-radius: 10px; background: #fec" },
        .{ "clone", "} span { border: 2px solid red; padding: 0 6px; box-decoration-break: clone; -webkit-box-decoration-break: clone" },
        .{ "inline-block", "} span { display: inline-block; width: 100px; border: 1px solid; vertical-align: top" },
    } },
    .{ .name = "list", .body = "<ul id=t><li>one<li>two<ul><li>three<li>four</ul><li>five</ul>", .style = "#t { font-size: 20px }", .cases = &.{
        .{ "disc", "" },
        .{ "square", "list-style: square" },
        .{ "decimal", "list-style: decimal" },
        .{ "roman", "list-style: upper-roman" },
        .{ "letters", "list-style: lower-alpha" },
        .{ "inside", "list-style: inside" },
        .{ "picture", "list-style: url(picture.png)" },
        .{ "text", "list-style: '> '" },
        .{ "marker", "} li::marker { color: red; font-size: 30px" },
        .{ "none", "list-style: none" },
    } },
    .{ .name = "picture", .body = "<img id=t src=picture.png>", .style = "#t { margin: 20px }", .cases = &.{
        .{ "itself", "" },
        .{ "larger", "width: 200px" },
        .{ "larger-pixels", "width: 200px; image-rendering: pixelated" },
        .{ "smaller", "width: 13px" },
        .{ "stretched", "width: 200px; height: 60px" },
        .{ "contain", "width: 200px; height: 150px; object-fit: contain; background: #ccc" },
        .{ "cover", "width: 200px; height: 50px; object-fit: cover" },
        .{ "no-fit", "width: 200px; height: 150px; object-fit: none; background: #ccc" },
        .{ "position", "width: 200px; height: 150px; object-fit: none; object-position: 10px 90%; background: #ccc" },
        .{ "round", "width: 120px; height: 120px; border-radius: 50%; object-fit: cover" },
        .{ "border", "border: 10px solid gold; padding: 5px; background: navy" },
        .{ "half", "width: 100px; opacity: 0.5" },
        .{ "turned", "width: 100px; transform: rotate(20deg)" },
    } },
    .{ .name = "clip", .body = "<div id=t><div></div></div>", .style = box ++ " #t { background: #cde } #t div { width: 260px; height: 100px; margin: 40px; background: linear-gradient(90deg, #f00, #00f) }", .cases = &.{
        .{ "visible", "" },
        .{ "hidden", "overflow: hidden" },
        .{ "hidden-round", "overflow: hidden; border-radius: 40px" },
        .{ "hidden-border", "overflow: hidden; border: 10px solid #0008; border-radius: 40px" },
        .{ "clip", "overflow: clip; overflow-clip-margin: 10px" },
        .{ "across", "overflow-x: clip" },
        .{ "circle", "clip-path: circle(50px)" },
        .{ "ellipse", "clip-path: ellipse(80px 40px at 50% 60%)" },
        .{ "inset", "clip-path: inset(20px 40px round 15px)" },
        .{ "polygon", "clip-path: polygon(50% 0, 100% 100%, 0 100%)" },
        .{ "polygon-hole", "clip-path: polygon(evenodd, 0 0, 100% 0, 100% 100%, 0 100%, 0 0, 25% 25%, 75% 25%, 75% 75%, 25% 75%, 25% 25%)" },
        .{ "path", "clip-path: path('M 20 20 Q 120 -40 180 60 T 60 110 Z')" },
        .{ "old", "position: absolute; clip: rect(10px, 150px, 90px, 30px)" },
        .{ "mask", "mask: linear-gradient(90deg, #000, transparent)" },
        .{ "mask-round", "mask: radial-gradient(circle, #000 40px, transparent 41px)" },
        .{ "scrolled", "overflow: scroll; scrollbar-width: none" },
    } },
    .{ .name = "layer", .body = "<div id=t><div></div><p>text</p></div>", .style = "body { background: url(picture.png) } " ++ box ++ " #t { background: #fc0 } #t div { width: 100px; height: 80px; background: #06c; float: left } #t p { font-size: 30px; margin: 30px 0 0 80px; position: relative }", .cases = &.{
        .{ "opacity", "opacity: 0.5" },
        .{ "multiply", "mix-blend-mode: multiply" },
        .{ "screen", "mix-blend-mode: screen" },
        .{ "overlay", "mix-blend-mode: overlay" },
        .{ "darken", "mix-blend-mode: darken" },
        .{ "lighten", "mix-blend-mode: lighten" },
        .{ "color-dodge", "mix-blend-mode: color-dodge" },
        .{ "color-burn", "mix-blend-mode: color-burn" },
        .{ "hard-light", "mix-blend-mode: hard-light" },
        .{ "soft-light", "mix-blend-mode: soft-light" },
        .{ "difference", "mix-blend-mode: difference" },
        .{ "exclusion", "mix-blend-mode: exclusion" },
        .{ "hue", "mix-blend-mode: hue" },
        .{ "saturation", "mix-blend-mode: saturation" },
        .{ "color", "mix-blend-mode: color" },
        .{ "luminosity", "mix-blend-mode: luminosity" },
        .{ "blur", "filter: blur(5px)" },
        .{ "brightness", "filter: brightness(1.5)" },
        .{ "contrast", "filter: contrast(50%)" },
        .{ "grey", "filter: grayscale(1)" },
        .{ "turn", "filter: hue-rotate(90deg)" },
        .{ "invert", "filter: invert(1)" },
        .{ "sepia", "filter: sepia(1)" },
        .{ "saturate", "filter: saturate(3)" },
        .{ "drop-shadow", "background: none; filter: drop-shadow(8px 8px 4px #000)" },
        .{ "two-filters", "filter: grayscale(1) blur(2px)" },
        .{ "backdrop", "background: #fff4; backdrop-filter: blur(6px)" },
        .{ "backdrop-invert", "background: none; backdrop-filter: invert(1)" },
    } },
    .{ .name = "transform", .body = "<div id=t>turned</div>", .style = "#t { width: 160px; height: 80px; margin: 60px; background: #6c9; border: 5px solid #333; font-size: 24px }", .cases = &.{
        .{ "move", "transform: translate(30px, 20px)" },
        .{ "move-half", "transform: translate(0.5px, 0.5px)" },
        .{ "scale", "transform: scale(1.5)" },
        .{ "smaller", "transform: scale(0.5)" },
        .{ "mirror", "transform: scaleX(-1)" },
        .{ "turn", "transform: rotate(30deg)" },
        .{ "turn-90", "transform: rotate(90deg)" },
        .{ "skew", "transform: skewX(20deg)" },
        .{ "matrix", "transform: matrix(1, 0.3, -0.2, 0.9, 10, 0)" },
        .{ "origin", "transform: rotate(20deg); transform-origin: 0 0" },
        .{ "single", "rotate: 10deg; scale: 1.2; translate: 20px" },
        .{ "deep", "transform: perspective(300px) rotateY(45deg)" },
        .{ "deep-both", "transform: perspective(300px) rotate3d(1, 1, 0, 40deg)" },
        .{ "back", "transform: rotateY(180deg); backface-visibility: hidden" },
        .{ "zoom", "zoom: 1.3" },
    } },
    .{ .name = "place", .body = "<div class=a>a</div><div id=t>b</div><div class=c>c</div>", .style = "div { width: 120px; height: 80px; background: #fbb; font-size: 20px } #t { background: #bfb } .c { background: #bbf }", .cases = &.{
        .{ "flow", "" },
        .{ "relative", "position: relative; left: 40px; top: -30px" },
        .{ "absolute", "position: absolute; left: 60px; top: 40px" },
        .{ "under", "position: relative; top: -40px; left: 40px; z-index: -1" },
        .{ "fixed", "position: fixed; right: 20px; bottom: 20px" },
        .{ "float", "float: right" },
        .{ "margins", "margin: -20px 0 -20px 60px" },
        .{ "over", "margin: -30px 0 -30px 30px; position: relative; z-index: 1; opacity: 0.8" },
    } },
    .{ .name = "table", .body = "<table id=t><tr><th>one<th>two<tr><td>three<td>four and more</table>", .style = "#t { margin: 20px; font-size: 18px } td, th { border: 2px solid #06c; padding: 6px }", .cases = &.{
        .{ "separate", "" },
        .{ "collapse", "border-collapse: collapse" },
        .{ "spacing", "border-spacing: 12px; background: #eee" },
        .{ "stripes", "border-collapse: collapse } tr:nth-child(2) { background: #cfc" },
        .{ "frame", "border: 6px double #900; border-collapse: collapse" },
    } },
    .{ .name = "columns", .body = "<div id=t>Quick wafting zephyrs vex bold Jim. The five boxing wizards jump quickly. Pack my box with five dozen liquor jugs. How vexingly quick daft zebras jump. Sphinx of black quartz, judge my vow.</div>", .style = "#t { width: 420px; font-size: 16px; margin: 20px }", .cases = &.{
        .{ "three", "columns: 3; column-gap: 20px" },
        .{ "rule", "columns: 3; column-gap: 20px; column-rule: 3px solid red" },
        .{ "rule-dotted", "columns: 2; column-gap: 40px; column-rule: 6px dotted blue" },
    } },
    .{ .name = "control", .body = "<input id=t>", .style = "body { font: 16px sans } #t { margin: 20px }", .cases = &.{
        .{ "field", "" },
        .{ "field-styled", "border: 2px solid #06c; border-radius: 8px; padding: 8px 12px; background: #eef" },
        .{ "field-plain", "appearance: none; border: 1px solid #999" },
    } },
};

/// Pages that are something else than a style for `#t`.
const others = [_][2][]const u8{
    .{ "control-button", "<button>Press me</button> <button disabled>Not me</button> <input type=submit value=Send>" },
    .{ "control-button-styled", "<button style='background: #06c; color: #fff; border: 0; border-radius: 6px; padding: 10px 20px; font: 16px sans'>Press me</button>" },
    .{ "control-checks", "<input type=checkbox> <input type=checkbox checked> <input type=radio> <input type=radio checked>" },
    .{ "control-select", "<select><option>One<option>Two</select> <select multiple size=3><option>One<option selected>Two<option>Three</select>" },
    .{ "control-text", "<textarea rows=3 cols=20>Some text\nin two lines</textarea> <input value=text> <input placeholder=placeholder>" },
    .{ "control-values", "<progress value=0.4></progress> <meter value=0.7></meter> <input type=range value=30>" },
    .{ "fieldset", "<fieldset><legend>Legend</legend>contents</fieldset>" },
    .{ "rule", "<p>above<hr>below" },
    .{ "details", "<details open><summary>Summary</summary>contents</details><details><summary>Closed</summary>contents</details>" },
    .{ "frame", "<iframe srcdoc='<body style=\"background: #cfc\">inside' width=200 height=100></iframe>" },
    .{ "frame-scrolls", "<iframe srcdoc='<body style=\"margin: 0; height: 900px; background: linear-gradient(red, blue)\">' width=200 height=100></iframe>" },
    .{ "picture-missing", "<img src=none.png alt='no picture' width=120 height=60>" },
    .{ "headings", "<h1>Heading one</h1><h2>Heading two</h2><h3>Heading three</h3><p>A paragraph.<blockquote>A quotation.</blockquote><pre>pre  formatted</pre>" },
    .{ "flex", "<div style='display: flex; gap: 10px; align-items: center; background: #eee; width: 400px'><div style='flex: 1; background: #fbb; height: 60px'></div><div style='flex: 2; background: #bfb; height: 90px'></div><div style='width: 50px; background: #bbf; height: 30px'></div></div>" },
    .{ "grid", "<div style='display: grid; grid: 60px 1fr / 1fr 2fr; gap: 10px; background: #eee; width: 400px; height: 200px'><div style='background: #fbb'></div><div style='background: #bfb'></div><div style='background: #bbf; grid-column: 1 / 3'></div></div>" },
    .{ "canvas", "<canvas id=c width=200 height=120></canvas><script>const x = c.getContext('2d'); x.fillStyle = '#fc0'; x.fillRect(10, 10, 100, 60); x.beginPath(); x.arc(130, 60, 40, 0, 7); x.fillStyle = '#06c8'; x.fill(); x.lineWidth = 6; x.strokeStyle = 'red'; x.beginPath(); x.moveTo(10, 110); x.bezierCurveTo(60, 10, 120, 180, 190, 20); x.stroke()</script>" },
    .{ "canvas-text", "<canvas id=c width=300 height=80></canvas><script>document.fonts.load('30px sans').then(() => { const x = c.getContext('2d'); x.font = '30px sans'; x.fillText('filled', 10, 40); x.strokeText('stroked', 120, 40) })</script>" },
    .{ "drawing-shapes", "<svg width=300 height=150><rect x=10 y=10 width=80 height=50 rx=10 fill=#fc0 stroke=#333 stroke-width=4 /><circle cx=150 cy=40 r=30 fill=#06c fill-opacity=.6 /><ellipse cx=230 cy=40 rx=40 ry=20 fill=none stroke=red stroke-dasharray='8 4' /><path d='M10 140 C 60 60 120 180 180 90 L 280 140 Z' fill=#9c6 /></svg>" },
    .{ "drawing-box", "<svg width=200 height=100 viewBox='0 0 40 40' style='background: #eee'><rect width=40 height=40 fill=#8cf /><line x1=0 y1=0 x2=40 y2=40 stroke=#000 /></svg>" },
    .{ "drawing-gradient", "<svg width=200 height=100><linearGradient id=g><stop stop-color=red /><stop offset=1 stop-color=blue /></linearGradient><rect width=200 height=100 fill='url(#g)' /></svg>" },
    .{ "drawing-text", "<svg width=300 height=60><text x=10 y=40 font-family=sans font-size=30>A drawing</text></svg>" },
    .{ "drawing-mask", "<svg width=440 height=130><defs><linearGradient id=g><stop stop-color=#fff /><stop offset=1 stop-color=#000 /></linearGradient><mask id=a><rect x=10 y=10 width=80 height=100 fill='url(#g)' /></mask><mask id=b maskContentUnits=objectBoundingBox><circle cx=.5 cy=.5 r=.4 fill=#fff /></mask><mask id=c style='mask-type: alpha'><circle cx=250 cy=60 r=30 fill='#0008' /></mask><mask id=d x=0 y=0 width=.5 height=1><rect width=440 height=130 fill=#fff /></mask></defs><rect x=10 y=10 width=80 height=100 fill=#06c mask='url(#a)' /><rect x=110 y=10 width=80 height=100 fill=#06c mask='url(#b)' /><rect x=210 y=10 width=80 height=100 fill=#06c mask='url(#c)' /><g mask='url(#d)'><rect x=310 y=10 width=50 height=100 fill=#c00 /><circle cx=390 cy=60 r=40 fill=#090 /></g></svg>" },
    .{ "drawing-markers", "<svg width=440 height=130><defs><marker id=a markerWidth=10 markerHeight=10 refX=5 refY=5 orient=auto viewBox='0 0 10 10'><path d='M0 0L10 5L0 10z' fill=#c00 /></marker><marker id=b markerWidth=4 markerHeight=4 refX=2 refY=2><circle cx=2 cy=2 r=2 fill=#06c /></marker></defs><path d='M20 100L100 30L180 100' fill=none stroke=#333 stroke-width=2 marker-end='url(#a)' marker-start='url(#b)' marker-mid='url(#b)' /><polyline points='220,30 260,100 320,40 400,90' fill=none stroke=#090 marker='url(#a)' style='marker: url(#a)' /></svg>" },
    .{ "drawing-filter", "<svg width=440 height=130><defs><filter id=a><feGaussianBlur stdDeviation=5 /></filter><filter id=b><feDropShadow dx=5 dy=5 stdDeviation=2 flood-color=#c00 /></filter><filter id=c><feColorMatrix type=saturate values=0 /></filter><filter id=d><feGaussianBlur in=SourceAlpha stdDeviation=3 /><feOffset dx=6 dy=6 result=o /><feMerge><feMergeNode in=o /><feMergeNode in=SourceGraphic /></feMerge></filter></defs><rect x=20 y=20 width=60 height=80 fill=#06c filter='url(#a)' /><rect x=120 y=20 width=60 height=80 fill=#06c filter='url(#b)' /><rect x=220 y=20 width=60 height=80 fill=#06c filter='url(#c)' /><rect x=320 y=20 width=60 height=80 fill=#06c filter='url(#d)' /></svg>" },
    .{ "drawing-filter-all", "<svg width=560 height=230><defs><filter id=a><feFlood flood-color=#fc0 width=50% /><feComposite operator=in in2=SourceGraphic /></filter><filter id=b color-interpolation-filters=sRGB><feComponentTransfer><feFuncR type=table tableValues='1 0' /><feFuncG type=linear slope=.5 intercept=.4 /><feFuncB type=gamma exponent=3 /></feComponentTransfer></filter><filter id=c><feMorphology operator=dilate radius=4 /></filter><filter id=d><feDiffuseLighting in=SourceAlpha surfaceScale=4 lighting-color=#fc6><feDistantLight azimuth=225 elevation=40 /></feDiffuseLighting></filter><filter id=e><feGaussianBlur in=SourceAlpha stdDeviation=3 result=b /><feSpecularLighting in=b surfaceScale=5 specularExponent=12 lighting-color=#fff><fePointLight x=-20 y=-40 z=80 /></feSpecularLighting><feComposite in2=SourceAlpha operator=in result=s /><feComposite in=SourceGraphic in2=s operator=arithmetic k2=1 k3=1 /></filter><filter id=f><feTurbulence baseFrequency=.05 numOctaves=2 seed=3 /><feComposite operator=in in2=SourceGraphic /></filter><filter id=g><feTurbulence type=fractalNoise baseFrequency=.03 result=n /><feDisplacementMap in=SourceGraphic in2=n scale=30 xChannelSelector=R yChannelSelector=G /></filter><filter id=h color-interpolation-filters=sRGB><feConvolveMatrix order=3 kernelMatrix='1 1 1 1 -8 1 1 1 1' preserveAlpha=true /></filter><filter id=i><feOffset x=0 y=0 width=20 height=20 /><feTile /></filter><filter id=j><feBlend in2=SourceGraphic mode=multiply /></filter><g id=w><rect width=70 height=80 fill=#06c /><circle cx=35 cy=40 r=25 fill=#e84 /></g></defs><g transform='translate(20 15)'><use href=#w filter='url(#a)' /></g><g transform='translate(125 15)'><use href=#w filter='url(#b)' /></g><g transform='translate(230 15)'><use href=#w filter='url(#c)' /></g><g transform='translate(335 15)'><use href=#w filter='url(#d)' /></g><g transform='translate(440 15)'><use href=#w filter='url(#e)' /></g><g transform='translate(20 125)'><use href=#w filter='url(#f)' /></g><g transform='translate(125 125)'><use href=#w filter='url(#g)' /></g><g transform='translate(230 125)'><use href=#w filter='url(#h)' /></g><g transform='translate(335 125)'><use href=#w filter='url(#i)' /></g><g transform='translate(440 125)'><use href=#w filter='url(#j)' /></g></svg>" },
    .{ "filter-element", "<svg width=0 height=0><filter id=a><feDropShadow dx=6 dy=6 stdDeviation=3 flood-color=#090 /></filter><filter id=b x=0 y=0 width=.5 height=1><feColorMatrix type=hueRotate values=120 /></filter><filter id=c primitiveUnits=objectBoundingBox><feOffset dx=.1 dy=.1 result=o /><feBlend in=SourceGraphic in2=o mode=screen /></filter></svg><style>div { display: inline-block; width: 100px; height: 80px; margin: 10px; background: #c30; border: 5px solid #036 }</style><div style='filter: url(#a)'>text</div><div style='filter: url(#b)'>text</div><div style='filter: url(#c) blur(1px)'>text</div><div style='filter: url(#none) blur(5px)'>text</div>" },
    .{ "drawing-pattern", "<svg width=440 height=130><defs><pattern id=a x=5 y=5 width=20 height=20 patternUnits=userSpaceOnUse><rect width=10 height=10 fill=red /><circle cx=15 cy=15 r=4 fill=blue /></pattern><pattern id=b width=.25 height=.25><circle cx=10 cy=10 r=8 fill=green /></pattern><pattern id=c width=.5 height=.5 viewBox='0 0 10 10'><path d='M0 0L10 10' stroke=#000 /></pattern><pattern id=d href=#a patternTransform='rotate(30)' /><pattern id=e x=.1 width=.2 height=.2 patternContentUnits=objectBoundingBox><rect width=.1 height=.1 fill=purple /></pattern></defs><rect x=10 y=10 width=70 height=100 fill='url(#a)' /><rect x=95 y=10 width=70 height=100 fill='url(#b)' /><rect x=180 y=10 width=70 height=100 fill='url(#c)' stroke=#888 /><rect x=265 y=10 width=70 height=100 fill='url(#d)' /><circle cx=390 cy=60 r=45 fill='url(#e)' stroke='url(#a)' stroke-width=8 /></svg>" },
    .{ "drawing-picture", "<svg width=420 height=130><image href=picture.png x=10 y=10 width=100 height=100 /><image href=picture.png x=120 y=10 width=80 height=100 preserveAspectRatio='xMaxYMin slice' /><image href=picture.png x=230 y=10 width=60 height=100 preserveAspectRatio=none /><image href=picture.png x=320 y=0 width=90 height=60 transform='rotate(15 320 0)' opacity=.6 /></svg>" },
    .{ "picture-poster", "<video poster=picture.png width=200 height=100 style='background: #eee'></video> <video poster=picture.png width=100 height=100 style='object-fit: cover'></video>" },
    .{ "picture-button", "<input type=image src=picture.png width=120 height=80> <input type=image src=picture.png>" },
    .{ "picture-object", "<object data=picture.png></object> <object data=picture.png width=120 height=80></object> <embed src=picture.png width=90 height=90>" },
    .{ "picture-drawn", "<img src=\"data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 10 10'><circle cx='5' cy='5' r='4' fill='red'/></svg>\" width=80> <img src=picture.png style='width: 80px; height: 80px; object-fit: contain; background: #eee'> <img src=picture.png style='border-radius: 50%; width: 80px; height: 80px; object-fit: cover'>" },
    .{ "dialog", "<p>what is behind it</p><dialog id=d style='border: 2px solid #333; padding: 20px'>In front</dialog><script>d.showModal()</script>" },
    .{ "popover", "<p>what is behind it</p><div popover id=d style='padding: 20px'>In front</div><script>d.showPopover()</script>" },
    .{ "focus-field", "<input value=field autofocus> <input value=other>" },
    .{ "focus-button", "<button id=b>Press me</button> <a href=#>a link</a><script>b.focus({ focusVisible: true })</script>" },
    .{ "ruby", "<p style='font-size: 24px'><ruby>base<rt>above</rt></ruby> and <sup>up</sup> <sub>down</sub> <mark>marked</mark> <kbd>key</kbd> <s>struck</s> <u>under</u></p>" },
    .{ "table-plain", "<table border=1 cellpadding=5><caption>A caption</caption><tr><th>Head<th>Two<tr><td>one<td>two<tr><td colspan=2 bgcolor=#ffc>both</table>" },
    .{ "list-definitions", "<dl><dt>Term<dd>What it is<dt>Another<dd>And that</dl><menu><li>a<li>b</menu>" },
    .{ "page-color", "<body style='background: #123; color: #fff'>light on dark" },
    .{ "page-picture", "<body style='background: url(picture.png) center fixed'>" },
    .{ "long", "<body style='background: linear-gradient(#fff, #09c)'><div style='height: 2000px; border-left: 10px dotted'></div>" },
};

const head =
    \\<!doctype html><meta charset=utf-8>
    \\<style>
    \\@font-face { font-family: sans; src: url(LiberationSans-Regular.ttf) }
    \\@font-face { font-family: sans; src: url(LiberationSans-Bold.ttf); font-weight: bold }
    \\@font-face { font-family: sans; src: url(LiberationSans-Italic.ttf); font-style: italic }
    \\@font-face { font-family: serif; src: url(LiberationSerif-Regular.ttf) }
    \\@font-face { font-family: mono; src: url(LiberationMono-Regular.ttf) }
    \\body, button, input, select, textarea { font-family: sans } pre, code { font-family: mono }
    \\
;

/// All of them, in `arena`.
pub fn all(arena: Allocator) Allocator.Error![]const Page {
    var out: std.ArrayList(Page) = .empty;
    for (&groups) |*group| for (group.cases) |case| try out.append(arena, .{
        .name = try std.fmt.allocPrint(arena, "{s}-{s}", .{ group.name, case[0] }),
        // (A generic family's name needs its quotes to be one of these.)
        .text = try quoted(arena, try std.fmt.allocPrint(arena, "{s}{s}\n#t {{ {s} }}\n</style>\n{s}\n", .{ head, group.style, case[1], group.body })),
    });
    for (&others) |other| try out.append(arena, .{ .name = other[0], .text = try quoted(arena, try std.fmt.allocPrint(arena, "{s}</style>\n{s}\n", .{ head, other[1] })) });
    return out.items;
}

/// `serif` alone is the browser's own font: here every one of the three names is one of the page's.
fn quoted(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    var out = text;
    for ([_][2][]const u8{ .{ "font-family: serif", "font-family: 'J Serif'" }, .{ "font-family: sans", "font-family: 'J Sans'" }, .{ "font-family: mono", "font-family: 'J Mono'" }, .{ "px sans", "px J Sans" }, .{ "font-family=sans", "font-family=\"J Sans\"" } }) |pair| out = try std.mem.replaceOwned(u8, arena, out, pair[0], pair[1]);
    return out;
}

/// `picture.png`: 60 by 40, four quarters in four colours with a round hole in the middle that nothing is in, and a dark line around.
pub fn picture(arena: Allocator) ![]const u8 {
    const png = @import("png_writer");
    const width = 60;
    const height = 40;
    const pixels = try arena.alloc(u8, width * height * 4);
    for (0..height) |y| for (0..width) |x| {
        const dx = @as(f64, @floatFromInt(x)) - 29.5;
        const dy = @as(f64, @floatFromInt(y)) - 19.5;
        const hole = dx * dx + dy * dy < 64;
        const edge = x == 0 or y == 0 or x == width - 1 or y == height - 1;
        const color: [4]u8 = if (edge) .{ 40, 40, 40, 255 } else if (hole) .{ 0, 0, 0, 0 } else if (y < 20) (if (x < 30) .{ 230, 60, 60, 255 } else .{ 60, 180, 80, 255 }) else (if (x < 30) .{ 60, 100, 220, 255 } else .{ 240, 200, 60, 255 });
        pixels[(y * width + x) * 4 ..][0..4].* = color;
    };
    return png.encode(arena, width, height, &.{ .whole = pixels });
}

test "every page has a name of its own, which is that of a file" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const pages = try all(arena);
    try testing.expect(pages.len >= 200);
    var names: std.StringHashMapUnmanaged(void) = .empty;
    for (pages) |page| {
        for (page.name) |c| try testing.expect(std.ascii.isLower(c) or std.ascii.isDigit(c) or c == '-');
        try testing.expect(!(try names.getOrPut(arena, page.name)).found_existing);
        try testing.expect(std.mem.indexOf(u8, page.text, "family: serif") == null);
        // As many rules as begin end.
        try testing.expectEqual(std.mem.count(u8, page.text, "{"), std.mem.count(u8, page.text, "}"));
    }
    const one: Picture = try .read(arena, try picture(arena));
    try testing.expectEqual(@as(u32, 60), one.width);
}
