//! A formula on a page (MathML Core; GitHub #2435): what its elements' styles come to, what its attributes say of them, and where its parts stand.
//!
//! The rows of kit/html_layout/math_test.zig have the places themselves, in a font whose letters are squares; here it is what a page reads of them.
const std = @import("std");
const testing = std.testing;
const Browser = @import("browser").Browser;

const Page = struct {
    browser: *Browser,

    fn open(body: []const u8) !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const markup = try std.fmt.allocPrint(testing.allocator, "<!doctype html><body style='margin:0'>{s}", .{body});
        defer testing.allocator.free(markup);
        try browser.current_context.?.loadHTML(markup, .{ .base_url = "http://math1.test/" });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const got = try self.browser.current_context.?.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        if (!std.mem.eql(u8, got, expected)) std.debug.print("{s}\n  expected: {s}\n  got:      {s}\n", .{ source, expected, got });
        try testing.expectEqualStrings(expected, got);
    }
};

test "an element of MathML computes to a math display, and no other element does (MathML Core 4.1)" {
    const page = try Page.open("<math id=m><mrow id=r><mi id=i>x</mi></mrow><mtable id=t><mtr id=w><mtd id=d></mtd></mtr></mtable></math><math id=b display=BLOCK></math><div id=h style='display:block math'></div><span id=s style='display:inline math'></span>");
    defer page.close();
    try page.expect("['m','r','i','t','w','d','b','h','s'].map(id=>getComputedStyle(document.getElementById(id)).display).join()", "math,block math,block math,inline-table,table-row,table-cell,block math,block,inline");
    try page.expect("for (const id of ['r','t','w','d']) document.getElementById(id).style.display='block math'; ['r','t','w','d'].map(id=>getComputedStyle(document.getElementById(id)).display).join()", "block math,table,table-row,table-cell");
    try page.expect("r.style.display='contents'; getComputedStyle(r).display", "none");
    try page.expect("r.style.display='grid'; getComputedStyle(r).display", "grid");
}

test "the attributes of a formula are its elements' styles (MathML Core 2.1.4 to 2.1.6, 3.2.2, 3.2.5)" {
    const page = try Page.open("<math id=m style='font-size:100px'><mrow id=a dir=rtl mathcolor=red mathbackground=lime mathsize=50px scriptlevel=1 displaystyle=true><mi id=b>x</mi><mi id=c mathvariant=normal>x</mi></mrow>" ++
        "<mspace id=s width=10px height=3px depth=4px></mspace><mspace id=p width=10% height=3px depth=50%></mspace></math>");
    defer page.close();
    const read = "((e,...names)=>names.map(n=>getComputedStyle(e)[n]).join())";
    try page.expect(read ++ "(a,'direction','color','backgroundColor','fontSize','mathDepth','mathStyle')", "rtl,rgb(255, 0, 0),rgb(0, 255, 0),50px,1,normal");
    try page.expect(read ++ "(b,'textTransform','fontSize')+'|'+" ++ read ++ "(c,'textTransform')", "math-auto,50px|none");
    try page.expect("[s,p].map(e=>{const r=e.getBoundingClientRect();return r.width+'x'+r.height}).join()", "10x7,0x3");
    // The text that a page has is the text that is in it.
    try page.expect("b.textContent+document.body.innerText", "xxx");
}

test "the parts of a formula stand beside one another, and what changes in one moves the others" {
    const page = try Page.open("<p style='font:20px sans-serif'><math id=m><mi id=a>x</mi><mrow id=r><mspace id=s width=30px height=40px></mspace></mrow><mn id=b>12</mn></math></p>");
    defer page.close();
    const box = "(e=>{const r=e.getBoundingClientRect(),o=m.getBoundingClientRect();return [r.x-o.x,r.y-o.y,r.width,r.height].map(Math.round).join()})";
    try page.expect("a.getBoundingClientRect().right===r.getBoundingClientRect().left&&r.getBoundingClientRect().right===b.getBoundingClientRect().left", "true");
    try page.expect(box ++ "(r).split(',').slice(1).join()", "0,30,40");
    try page.expect("const was=b.getBoundingClientRect().x; s.setAttribute('width','50px'); b.getBoundingClientRect().x-was", "20");
    try page.expect("const high=m.getBoundingClientRect().height; s.setAttribute('height','60px'); m.getBoundingClientRect().height-high", "20");
    try page.expect("a.remove(); r.getBoundingClientRect().x-m.getBoundingClientRect().x", "0");
    try page.expect("b.textContent='x'.repeat(5); m.getBoundingClientRect().right===b.getBoundingClientRect().right", "true");
}

test "a link in a formula is seen as one, and another `a` is not" {
    const page = try Page.open("<math><a id=a href=x><mi>x</mi></a><a id=b><mi>x</mi></a></math>");
    defer page.close();
    try page.expect("[a,b].map(e=>{const s=getComputedStyle(e);return s.color+s.textDecorationLine+s.cursor}).join()", "rgb(0, 0, 238)underlinepointer,rgb(0, 0, 0)noneauto");
}

test "the text of a formula is one line, and one that is a block of the page has its own" {
    const page = try Page.open("<p id=p>is <math><mi>x</mi><mo>+</mo><mrow><mi>y</mi></mrow></math> so</p><div id=d>is <math display=block><mi>x</mi><mo>=</mo><mn>1</mn></math> so</div>");
    defer page.close();
    try page.expect("JSON.stringify(p.innerText)", "\"is x+y so\"");
    try page.expect("JSON.stringify(d.innerText)", "\"is\\nx=1\\nso\"");
}

test "a fraction, a root, the scripts of a letter and an operator between two others stand as in a formula (MathML Core 3.2.4, 3.3.2, 3.3.3, 3.4)" {
    const page = try Page.open("<math id=m style='font-size:20px'><mfrac id=f><mn id=a>1</mn><mn id=b>12</mn></mfrac><mo id=o>=</mo><msqrt id=r><mspace id=s width=30px height=40px></mspace></msqrt>" ++
        "<msubsup id=u><mi id=x>x</mi><mn id=i>1</mn><mn id=p>2</mn></msubsup><mrow><mo id=l>(</mo><mspace height=80px></mspace><mo>)</mo></mrow></math>");
    defer page.close();
    try page.expect("const at=e=>e.getBoundingClientRect(); at(a).bottom<=at(b).top&&Math.abs(at(a).x+at(a).width/2-at(b).x-at(b).width/2)<0.1", "true");
    // "thickmathspace" on both sides of the sign.
    try page.expect("[at(o).left-at(f).right, at(r).left-at(o).right].map(n=>n.toFixed(1)).join()", "5.6,5.6");
    try page.expect("at(s).left>at(r).left&&at(s).top>at(r).top&&at(r).right===at(s).right", "true");
    try page.expect("at(i).left>=at(x).right&&at(p).bottom<=at(i).top&&at(p).top<at(x).top&&at(i).width<at(b).width", "true");
    try page.expect("at(l).height>=80", "true");
    // What changes in one moves the others.
    try page.expect("const was=at(r).height; s.setAttribute('height','70px'); at(r).height-was>15", "true");
    try page.expect("const wide=at(f).width; b.textContent='1234'; at(f).width>wide", "true");
}
