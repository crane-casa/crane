// /performance/'s own script (tools/perf_bench/linux_report.zig puts it in the page). The page is whole without it: it
// finds a test in the tables, by its name or its plain words, and shows a bar's exact number and a test's words.
(() => {
  const $ = (id) => document.getElementById(id), tools = $("test-tools"), q = $("test-filter"), only = $("test-behind"), count = $("test-count");
  const tables = [...document.querySelectorAll("table.tests")];
  for (const t of tables) {
    t.order = [...t.tBodies[0].rows];
    for (const r of t.order) r.said = (r.cells[0].dataset.tip ?? r.cells[0].textContent).toLowerCase(); // its name and its words
  }
  function show() {
    const text = q.value.trim().toLowerCase();
    for (const t of tables) {
      let n = 0;
      const rows = only.checked ? [...t.order].sort((a, b) => (b.dataset.gap ?? 0) - (a.dataset.gap ?? 0)) : t.order;
      for (const r of rows) { r.hidden = !(r.said.includes(text) && (!only.checked || r.dataset.gap > 1)); if (!r.hidden) n++; }
      t.tBodies[0].append(...rows);
      if (t.offsetParent) count.textContent = n === 1 ? "1 test" : `${n} tests`;
    }
  }
  tools.hidden = false;
  q.addEventListener("input", show); only.addEventListener("change", show);
  for (const m of document.querySelectorAll('[name="measure"]')) m.addEventListener("change", show);
  show();
  const tip = $("tip");
  document.addEventListener("pointermove", (e) => {
    const on = e.target.closest?.("[data-tip]");
    if (!on) { tip.hidden = true; return; }
    const [what, exact] = on.dataset.tip.split("|"), b = document.createElement("b");
    b.textContent = exact; tip.replaceChildren(b, what); tip.hidden = false;
    tip.style.left = Math.max(8, Math.min(e.clientX + 14, innerWidth - tip.offsetWidth - 8)) + "px";
    tip.style.top = (e.clientY + tip.offsetHeight + 24 > innerHeight ? e.clientY - tip.offsetHeight - 12 : e.clientY + 16) + "px";
  });
})();
