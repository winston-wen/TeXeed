'use strict';

const prototypeComposerModels = {
  serverDefault: '服务端默认',

  effortOptions(model) {
    if (model === 'example-model-b') return [['服务端默认', '默认·中'], ['中', '中'], ['低', '低']];
    if (model === 'gpt-6.1-sol' || model === 'codex/gpt-6.1-sol') {
      return [['服务端默认', '默认·高'], ...['低', '中', '高', '很高', '最高'].map(value => [value, value])];
    }
    return [['服务端默认', '服务端默认']];
  },

  effortAfterModelChange(model, effort) {
    return this.effortOptions(model).some(([value]) => value === effort) ? effort : this.serverDefault;
  },

  setOptions(select, choices, selected) {
    if (selected && !choices.some(([value]) => value === selected)) {
      choices = [...choices, [selected, selected + '（当前不可用）']];
    }
    select.replaceChildren(...choices.map(([value, label]) => new Option(label, value)));
    select.value = selected;
  }
};
