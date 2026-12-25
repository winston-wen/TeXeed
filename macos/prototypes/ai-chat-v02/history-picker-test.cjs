'use strict';

const picker = dialog => dialog.getByRole('combobox', {name:'选择本轮版本'});
async function chooseHistoryVersion(dialog, version) {
  const choice = picker(dialog);
  if (await choice.getAttribute('aria-expanded') !== 'true') await choice.click();
  await dialog.locator('[role="option"][data-version="'+version+'"]').click();
}
module.exports = {picker,chooseHistoryVersion};
