// The prototype simulates editor tabs with a file selector.
function setupActiveSource(current, paths) {
  const picker = document.getElementById('source-picker');
  const chip = document.getElementById('active-source');
  const excluded = new Set();
  for (const path of new Set(paths)) picker.add(new Option(path, path));
  if (picker.options.length > 1) picker.selectedIndex = 1;
  function selected() { return excluded.has(current().id) ? null : picker.value || null; }
  function render() {
    const active = selected();
    chip.hidden = !picker.value;
    chip.querySelector('span').textContent = active ? active.split('/').pop() : '当前文件';
    chip.querySelector('i').textContent = active ? '×' : '+';
    chip.title = picker.value + '\n' + (active ? '当前文件 · 点击移出上下文' : '恢复当前文件上下文');
    chip.setAttribute('aria-label', chip.title);
  }
  picker.onchange = () => { excluded.clear(); render(); };
  chip.onclick = () => {
    if (selected()) excluded.add(current().id); else excluded.delete(current().id);
    render();
    document.getElementById('composer').focus();
  };
  return { selected, render };
}
