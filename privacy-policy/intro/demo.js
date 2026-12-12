'use strict';
const controls = document.querySelector('.switches');
const view = document.querySelector('#demo-view');
const buttons = [...controls.querySelectorAll('button')];
const labels = [...view.querySelectorAll('[data-cn][data-en]')];
controls.hidden = false;
for (const button of buttons) {
  button.addEventListener('click', () => {
    const original = button.dataset.mode === 'source';
    for (const label of labels) {
      label.textContent = original ? label.dataset.en : label.dataset.cn;
      label.lang = original ? 'en' : 'zh-CN';
    }
    for (const b of buttons) b.setAttribute('aria-pressed', String(b === button));
  });
}
