(() => {
  const tabs = [...document.querySelectorAll('[role="tab"]')];
  const panels = {
    devices: document.getElementById('devices-panel'),
    status: document.getElementById('status-panel')
  };

  function activateTab(name, moveFocus = false) {
    tabs.forEach(tab => {
      const active = tab.dataset.tab === name;
      tab.classList.toggle('is-active', active);
      tab.setAttribute('aria-selected', String(active));
      tab.tabIndex = active ? 0 : -1;
      if (active && moveFocus) tab.focus();
    });
    Object.entries(panels).forEach(([key, panel]) => {
      panel.hidden = key !== name;
    });
  }

  tabs.forEach((tab, index) => {
    tab.addEventListener('click', () => activateTab(tab.dataset.tab));
    tab.addEventListener('keydown', event => {
      if (!['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(event.key)) return;
      event.preventDefault();
      let next = index;
      if (event.key === 'ArrowLeft') next = (index + 1) % tabs.length;
      if (event.key === 'ArrowRight') next = (index - 1 + tabs.length) % tabs.length;
      if (event.key === 'Home') next = 0;
      if (event.key === 'End') next = tabs.length - 1;
      activateTab(tabs[next].dataset.tab, true);
    });
  });
  activateTab('devices');

  const applyButton = document.getElementById('apply-button');
  const deviceInputs = [...document.querySelectorAll('input[name="device"]:not(:disabled)')];
  const verificationCard = document.getElementById('verification-card');
  function updateSelection() {
    const selected = deviceInputs.filter(input => input.checked).length;
    applyButton.hidden = selected === 0;
    verificationCard.hidden = selected === 0;
    const count = document.getElementById('selected-count');
    if (count) count.textContent = selected + (selected === 1 ? ' جهاز' : ' أجهزة');
  }
  const detectedCount = document.getElementById('detected-count');
  const detectedDevices = document.querySelectorAll('#device-list .device-row').length;
  if (detectedCount) detectedCount.textContent = String(detectedDevices);
  deviceInputs.forEach(input => input.addEventListener('change', updateSelection));
  updateSelection();

  const bypassButtons = [...document.querySelectorAll('[data-bypass], #bypass-switch')];
  function setBypass(value) {
    bypassButtons.forEach(button => {
      button.setAttribute(button.classList.contains('bypass-pill') ? 'aria-pressed' : 'aria-checked', String(value));
      button.classList.toggle('is-on', value);
    });
    document.querySelectorAll('.bypass-copy small').forEach(label => {
      label.textContent = value ? 'التجاوز مفعّل — المعالجة متوقفة مؤقتًا' : 'التحكم في المعالجة على مستوى التطبيق';
    });
  }
  bypassButtons.forEach(button => button.addEventListener('click', () => {
    const current = button.classList.contains('bypass-pill')
      ? button.getAttribute('aria-pressed') === 'true'
      : button.getAttribute('aria-checked') === 'true';
    setBypass(!current);
  }));

  const refresh = document.getElementById('refresh-button');
  refresh.addEventListener('click', () => {
    refresh.classList.remove('is-refreshing');
    void refresh.offsetWidth;
    refresh.classList.add('is-refreshing');
    const label = refresh.querySelector('span');
    label.textContent = 'تم التحديث';
    window.setTimeout(() => {
      label.textContent = 'تحديث';
      refresh.classList.remove('is-refreshing');
    }, 1000);
  });

  applyButton.addEventListener('click', () => {
    const selected = deviceInputs.filter(input => input.checked).map(input => input.value);
    if (!selected.length) return;
    applyButton.textContent = 'تم التطبيق (محاكاة)';
    window.setTimeout(() => { applyButton.textContent = 'تطبيق المعالجة على الجهاز'; }, 1300);
  });
})();