//! A static NodeList - querySelectorAll's, a record's lists - holds its nodes for script through dom.node_holds.ListNodes (refcount
//! step 5b, lane rc5; GitHub #934). What a search found below a node is in that node's tree, which a counted reference on any node of it
//! keeps (decision D1): the list takes one, on the node that was searched. Just before an element leaves a tree of the document, the list
//! takes one on each of its nodes, as WebKit's StaticNodeList (`Vector<Ref<Node>>`) has from the start, and gives them back when it ends.
//! A list of a node or two has one on each from the start.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const runtime = h.runtime;
const engine = h.engine;
const dom = h.dom;
const Page = h.Page;
const onFreshThread = h.onFreshThread;
const expectCount = h.expectCount;

fn staticListCountsItsNodes() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<p id=a></p><div id=host><p id=b></p><p></p><p></p></div><i id=other>text</i>';
        \\globalThis.a = document.getElementById('a');
        \\globalThis.b = document.getElementById('b');
        \\globalThis.host = document.getElementById('host');
        \\globalThis.other = document.getElementById('other');
    );
    const a = try page.node("a");
    const b = try page.node("b");
    const host = try page.node("host");
    const document = try page.node("document");
    try expectCount(1, a, "a, before any list");
    const of_document = dom.refcount.count(document);
    try page.run("globalThis.list1 = document.querySelectorAll('p'); globalThis.list2 = host.querySelectorAll('p'); globalThis.few = host.querySelectorAll('#b'); globalThis.none = host.querySelectorAll('#c');");
    try expectCount(1, a, "a, in one list");
    try expectCount(2, b, "b, in two lists, and held by a list of one");
    try expectCount(of_document + 1, document, "the document, searched once");
    try expectCount(2, host, "host, searched for three nodes, for one and for none");
    // A Text is no list's, and an element that comes takes nothing away.
    try page.run("other.textContent = 'another'; other.firstChild.remove(); other.append(document.createElement('u'));");
    try expectCount(1, a, "a, after a Text left the tree");
    try expectCount(2, host, "host, after a Text left the tree");
    // An element that leaves is asked for by no list, and every list is told.
    try page.run("other.remove();");
    try expectCount(2, a, "a, held by one list");
    try expectCount(4, b, "b, held by three lists");
    try expectCount(of_document, document, "the document, whose tree keeps no list's nodes now");
    try expectCount(1, host, "host, whose tree keeps no list's nodes now");
    // The next list counts on the tree again.
    try page.run("globalThis.list3 = host.querySelectorAll('p');");
    try expectCount(4, b, "b, held by three lists and in a fourth");
    try expectCount(2, host, "host, searched again");
    try page.run("list1 = list3 = null;");
    try page.collect();
    try expectCount(1, a, "a, after its list was collected");
    try expectCount(3, b, "b, held by the two other lists");
    try expectCount(1, host, "host, after the list that counted on it was collected");
    try page.run("list2 = few = none = null;");
    try page.collect();
    try expectCount(1, b, "b, after every list");
}

test "a static NodeList takes one counted reference while its nodes are in one tree, one on each before an element leaves it, and gives them back" {
    try onFreshThread(staticListCountsItsNodes);
}
