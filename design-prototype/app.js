(() => {
  const tabs = [...document.querySelectorAll('[role="tab"]')];
  const panels = {
    devices: document.getElementById('devices-panel'),
    status: document.getElementById('status-panel')
  };
  const statusPreviewTools = document.getElementById('status-preview-tools');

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
    statusPreviewTools.hidden = name !== 'status';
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

  const statusStatePreview = document.getElementById('status-state-preview');
  const statusCard = document.querySelector('#status-panel .status-card');
  const connectedLabel = statusCard.querySelector('.connected-label');
  const statusMessageTitle = statusCard.querySelector('.status-message strong');
  const statusMessageDetail = statusCard.querySelector('.status-message span');
  const statusStateCopy = {
    NO_SELECTION: ['لا يوجد جهاز', 'لا يوجد ميكروفون محدد', 'اختر ميكروفونًا من تبويب اختيار الأجهزة.'],
    WAITING_APO: ['بانتظار APO', 'جارٍ انتظار تهيئة APO', 'لم يصل تأكيد جاهزية مسار المعالجة بعد.'],
    IDLE: ['جاهز', 'APO جاهز — IDLE', 'المسار جاهز وينتظر وصول إطارات الصوت.'],
    PROCESSING: ['متصل', 'المعالجة نشطة', 'الصوت يمر عبر مسار المعالجة الحالي.'],
    RECOVERING: ['استعادة', 'RECOVERING', 'يجري استعادة اتصال مسار المعالجة.'],
    FALLBACK: ['وضع احتياطي', 'FALLBACK', 'الصوت يعمل عبر مسار احتياطي دون تأكيد المعالجة المعتادة.'],
    BYPASS: ['BYPASS', 'المعالجة متجاوزة', 'يمر الصوت الأصلي دون مؤثرات المعالجة.'],
    DISABLED: ['متوقف', 'DISABLED', 'محرك المعالجة متوقف حاليًا.'],
    STALE: ['بيانات قديمة', 'STALE', 'لا توجد بيانات حالة حديثة؛ لا يمكن تأكيد النشاط الحالي.']
  };
  function showStatusState(state) {
    const copy = statusStateCopy[state] || statusStateCopy.PROCESSING;
    statusCard.dataset.statusState = state;
    connectedLabel.textContent = copy[0];
    statusMessageTitle.textContent = copy[1];
    statusMessageDetail.textContent = copy[2];
    statusCard.setAttribute('aria-label', 'بطاقة الحالة — ' + copy[1]);
  }
  statusStatePreview.addEventListener('change', () => showStatusState(statusStatePreview.value));
  showStatusState(statusStatePreview.value);

  const applyButton = document.getElementById('apply-button');
  const deviceInputs = [...document.querySelectorAll('input[name="device"]:not(:disabled)')];
  const verificationCard = document.getElementById('verification-card');
  function updateSelection() {
    const selected = deviceInputs.filter(input => input.checked).length;
    applyButton.hidden = selected === 0;
    verificationCard.hidden = selected === 0;
  }
  const detectedDevices = document.querySelectorAll('#device-list .device-row').length;
  const deviceTotal = document.getElementById('device-total');
  if (deviceTotal) deviceTotal.textContent = 'أجهزة ' + detectedDevices;
  deviceInputs.forEach(input => input.addEventListener('change', () => {
    if (input.checked) {
      deviceInputs.forEach(other => {
        if (other !== input) other.checked = false;
      });
    }
    updateSelection();
  }));
  updateSelection();

  const bypassButtons = [...document.querySelectorAll('#bypass-switch')];
  function setBypass(value) {
    bypassButtons.forEach(button => {
      button.setAttribute('aria-pressed', String(value));
      button.classList.toggle('is-on', value);
    });
    document.querySelectorAll('.bypass-pill span').forEach(label => {
      label.textContent = value ? 'التجاوز مفعّل — المعالجة متوقفة مؤقتًا' : 'إيقاف المعالجة مؤقتًا لجميع الأجهزة';
    });
  }
  bypassButtons.forEach(button => button.addEventListener('click', () => {
    const current = button.getAttribute('aria-pressed') === 'true';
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