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

  renderUsage(label, model, usage) {
    const capacity = ['gpt-6.1-sol', 'codex/gpt-6.1-sol'].includes(model) ? 1000 : 0;
    const measured = usage?.model === model ? usage.tokens : null;
    label.textContent = capacity ? ((measured ?? 0) * 100 / capacity).toFixed(1) + '%' : '—';
    label.title = measured === null
      ? capacity ? '回放模型尚无请求用量。' : '回放模型未提供上下文窗口大小。'
      : '最近一次模拟请求占用 ' + measured + ' tokens。' + (capacity ? '示例窗口 ' + capacity + ' tokens。' : '');
  },

  setOptions(select, choices, selected) {
    if (selected && !choices.some(([value]) => value === selected)) {
      choices = [...choices, [selected, selected + '（当前不可用）']];
    }
    select.replaceChildren(...choices.map(([value, label]) => new Option(label, value)));
    select.value = selected;
  }
};
