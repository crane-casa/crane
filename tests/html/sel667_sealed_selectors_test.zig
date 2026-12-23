//! A rule's selector with a :has() in it, shared by the rules nested in it, is what the parser made when the sheet goes: a
//! style match writes nothing into it (tests/dom/sel667_sealed_selectors_test.zig asks that of every kind of selector). The
//! page that ended the process, where the seal of the shared selector is looked at: css/selectors/invalidation/
//! has-css-nesting-shared.html, whose sheet went with the next page's collection.
const helpers = @import("edges_node_holders_helpers.zig");

fn nestedRulesUnderHas() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = `<style>
        \\  #a:has(.test) { & #b { color: rgb(1, 0, 0) } & + #c { color: rgb(1, 0, 0) } & .w { & #d { color: rgb(1, 0, 0) } } }
        \\  #e:is(:has(.test) .o) { & #f { color: rgb(1, 0, 0) } }
        \\</style><style>#e:has(~ .test .x) { & #f { background-color: rgb(1, 0, 0) } }</style>`;
        \\document.body.innerHTML = '<main><div id=a><i></i><div id=b></div><div class=w><div id=d></div></div></div><div id=c></div><div><div id=e class=o><div id=f></div></div><i></i></div></main>';
        \\const read = () => ['b', 'c', 'd', 'f'].filter((id) => getComputedStyle(document.getElementById(id)).color === 'rgb(1, 0, 0)').join('');
        \\const [one, two] = document.querySelectorAll('i'), said = [read()];
        \\one.className = 'test'; said.push(read()); one.className = ''; said.push(read());
        \\two.className = 'test'; said.push(read()); two.className = ''; said.push(read());
        \\if (said.join() !== ',bcdf,,f,') throw new Error(said.join());
        \\for (const style of document.querySelectorAll('style')) style.remove();
        \\if (read()) throw new Error('styled with no sheet: ' + read());
    );
    try page.turn();
    try page.run("collectNow();");
}

test "the sheet of nested rules under a :has() goes with its page" {
    try helpers.onFreshThread(nestedRulesUnderHas);
}
