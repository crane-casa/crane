// What using a page leaves in it, once (used-page.html says why): an element that was focused, a popover and a dialog that
// were shown, styles that were read, a style sheet with a url(), a mutation observer on another subtree and an icon drawn by
// a <use>. The page's own markup, which this puts at the start of its body.
let used = null;
function usePage() {
  if (used) return;
  if (typeof HTMLElement.prototype.showPopover !== 'function' || typeof HTMLDialogElement !== 'function') throw new perf.Unsupported('popovers and dialogs');
  document.head.insertAdjacentHTML('beforeend', '<style>.badge { background-image: url("data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"); } .row { color: rgb(20, 20, 20); }</style>');
  document.body.insertAdjacentHTML('afterbegin', `
    <svg width="16" height="16"><defs><symbol id="icon" viewBox="0 0 16 16"><path d="M2 2h12v12H2z"></path></symbol></defs><use href="#icon"></use></svg>
    <button id="menu" class="badge">Menu</button>
    <div id="tip" popover>Tip</div>
    <dialog id="question"><button>Close</button></dialog>
    <ul id="feed"><li class="row">News</li></ul>`);
  const $ = (id) => document.getElementById(id);
  $('menu').focus();
  $('tip').showPopover();
  $('tip').hidePopover();
  $('question').showModal();
  $('question').close();
  const read = getComputedStyle($('feed').firstChild).color + getComputedStyle($('menu')).backgroundImage;
  const observer = new MutationObserver((records) => { used.records += records.length; });
  observer.observe($('feed'), { childList: true, subtree: true, attributes: true, characterData: true });
  used = { read, observer, records: 0 };
}
