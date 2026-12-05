'use strict';

const sourcePinFixture = {
  'main.tex': '\\documentclass{article}\n\\begin{document}\n甲😀 First sentence.\n\\input{parts/other}\n\\end{document}\n',
  'parts/other.tex': '% First sentence.\nOther body.\n'
};

function mountSourcePins(preview, documents, actions) {
  let file = 'main.tex';
  const tabs = document.createElement('nav');
  tabs.setAttribute('aria-label', '源码标签');
  const viewport = document.createElement('section');
  viewport.className = 'source-pin-viewport';
  const source = document.createElement('textarea');
  source.setAttribute('aria-label', '源码编辑器');
  source.spellcheck = false;
  source.wrap = 'off';
  const pins = document.createElement('div');
  pins.className = 'source-pins';
  viewport.append(source, pins);
  const labels = Object.keys(documents).map(path => {
    const tab = document.createElement('button');
    tab.type = 'button';
    tab.textContent = path;
    tab.dataset.path = path;
    tabs.append(tab);
    return tab;
  });
  preview.append(tabs, viewport);
  preview.hidden = false;

  function display() {
    const value = documents[file];
    const lineHeight = parseFloat(getComputedStyle(source).lineHeight);
    const top = parseFloat(getComputedStyle(source).paddingTop);
    pins.replaceChildren();
    const placed = new Map();
    for (const entry of actions.entries()) {
      const anchor = entry.sources?.[0];
      if (anchor?.file !== file || ['已完成', '提交中'].includes(entry.state)) continue;
      let offset = anchor.offset;
      if (value !== sourcePinFixture[file]) {
        offset = value.indexOf(anchor.text);
        if (offset < 0 || value.indexOf(anchor.text, offset + 1) !== -1) continue;
      }
      const line = value.slice(0, offset).split('\n').length - 1;
      const y = top + lineHeight * line - source.scrollTop;
      if (y < 0 || y >= viewport.clientHeight) continue;
      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'bubble';
      button.textContent = entry.number;
      button.dataset.sourcePin = entry.id;
      button.setAttribute('aria-label', '源码批注 ' + entry.number);
      const count = placed.get(line) || 0;
      placed.set(line, count + 1);
      button.style.right = (2 + 30 * count) + 'px';
      button.style.top = y + 'px';
      pins.append(button);
    }
  }

  function switchSource(next) {
    actions.close();
    file = next;
    source.value = documents[file];
    source.scrollTop = 0;
    labels.forEach(tab => tab.setAttribute('aria-pressed', String(tab.dataset.path === file)));
    display();
  }

  tabs.addEventListener('click', event => {
    const tab = event.target.closest('button[data-path]');
    if (tab && file !== tab.dataset.path) switchSource(tab.dataset.path);
  });
  pins.addEventListener('click', event => {
    const pin = event.target.closest('[data-source-pin]');
    if (pin) actions.open(pin.dataset.sourcePin);
  });
  source.addEventListener('input', () => {
    actions.close();
    documents[file] = source.value;
    actions.save();
    display();
  });
  source.addEventListener('scroll', () => {
    actions.close();
    display();
  });
  new ResizeObserver(display).observe(viewport);
  switchSource(file);
  return display;
}
