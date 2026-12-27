(() => {
  const versionMeta = document.querySelector('meta[name="micbridge-version"]');
  const versionBadge = document.getElementById('app-version');
  const packageVersion = versionMeta?.content?.trim();
  if (versionBadge && packageVersion && packageVersion !== '__MICBRIDGE_PACKAGE_VERSION__') {
    versionBadge.textContent = packageVersion;
  }

  const previewMode = new URLSearchParams(window.location.search).get('preview') === '1';
  document.body.classList.toggle('preview-mode', previewMode);

  const tabs = [...document.querySelectorAll('[role="tab"]')];
  const panels = {
    devices: document.getElementById('devices-panel'),
    status: document.getElementById('status-panel')
  };
  const statusPreviewTools = document.getElementById('status-preview-tools');
  const verificationPreviewTools = document.getElementById('verification-preview-tools');
  const applyPreviewTools = document.getElementById('apply-preview-tools');
  const appliedDevicePreviewTools = document.getElementById('applied-device-preview-tools');
  const statusPreviewToolsStack = document.getElementById('status-preview-tools-stack');
  const processingPreviewTools = document.getElementById('processing-control-preview-tools');
  const devicePreviewToolsStack = document.getElementById('device-preview-tools-stack');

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
    statusPreviewTools.hidden = !previewMode || name !== 'status';
    statusPreviewToolsStack.hidden = !previewMode || name !== 'status';
    processingPreviewTools.hidden = !previewMode || name !== 'status';
    devicePreviewToolsStack.hidden = !previewMode || name !== 'devices';
    verificationPreviewTools.hidden = !previewMode || name !== 'devices';
    applyPreviewTools.hidden = !previewMode || name !== 'devices';
    appliedDevicePreviewTools.hidden = !previewMode || name !== 'status';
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

  if (previewMode) {
    const processingStatePreview = document.getElementById('processing-control-state-preview');
    const stopProcessingButton = document.getElementById('stop-processing-button');
    const stopProcessingLabel = stopProcessingButton.querySelector('.processing-stop-label');
    const processingIcon = stopProcessingButton.querySelector('.processing-pause-icon');
    function showProcessingControlState(state) {
      const waiting = state === 'WAITING_FOR_APO';
      const processingEnabled = state === 'PAUSE';
      const playRequested = state === 'PLAY';
      stopProcessingButton.disabled = waiting;
      stopProcessingButton.dataset.processingState = state;
      stopProcessingButton.classList.toggle('is-play', playRequested);
      processingIcon.hidden = waiting;
      if (waiting) {
        stopProcessingLabel.textContent = 'بانتظار التحقق من ارتباط الميكروفون بمحرك APO';
        stopProcessingButton.title = 'يتطلب التشغيل تأكيدًا حديثًا لارتباط الميكروفون الحالي بـ APO.';
      } else if (processingEnabled) {
        stopProcessingLabel.textContent = 'إيقاف المعالجة لهذا المايك وتمرير الصوت الأصلي';
        stopProcessingButton.title = 'إيقاف المعالجة لهذا الميكروفون فقط وتمرير الصوت الأصلي.';
      } else {
        stopProcessingLabel.textContent = 'تشغيل المعالجة لهذا المايك';
        stopProcessingButton.title = 'تشغيل المعالجة لهذا الميكروفون فقط.';
      }
      processingIcon.innerHTML = processingEnabled
        ? '<path d="M8 5v14M16 5v14" />'
        : '<path d="M5 3L21 12L5 21Z" fill="currentColor" stroke="none" />';
      stopProcessingButton.setAttribute('aria-label', stopProcessingLabel.textContent);
    }
    processingStatePreview.addEventListener('change', () => showProcessingControlState(processingStatePreview.value));
    stopProcessingButton.addEventListener('click', () => {
      if (stopProcessingButton.disabled) return;
      const nextState = stopProcessingButton.dataset.processingState === 'PLAY' ? 'PAUSE' : 'PLAY';
      processingStatePreview.value = nextState;
      showProcessingControlState(nextState);
    });
    showProcessingControlState(processingStatePreview.value);

    const statusStatePreview = document.getElementById('status-state-preview');
    const statusCard = document.querySelector('#status-panel .status-card');
    const connectedLabel = statusCard.querySelector('.connected-label');
    const statusMessageTitle = statusCard.querySelector('.status-message strong');
    const statusMessageDetail = statusCard.querySelector('.status-message span');
    const statusStateCopy = {
      NO_SELECTION: ['لا يوجد جهاز', 'لا يوجد ميكروفون محدد', 'اختر ميكروفونًا من تبويب اختيار الأجهزة.'],
      WAITING_FOR_APO: ['بانتظار APO', 'جارٍ انتظار تهيئة APO', 'لم يصل تأكيد جاهزية مسار المعالجة بعد.'],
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
  
    const appliedDeviceCard = document.getElementById('applied-device-card');
    const appliedDeviceStatePreview = document.getElementById('applied-device-state-preview');
    const appliedDeviceTitle = document.getElementById('applied-device-title');
    const appliedDeviceName = document.getElementById('applied-device-name');
    const appliedDeviceCheck = document.getElementById('applied-device-check');
    const appliedDeviceCopy = {
      NO_DATA: ['جهاز الميكروفون المطبق عليه APO', 'لا توجد بيانات جهاز حديثة'],
      REPORTED: ['آخر معرّف جهاز أبلغ عنه APO', 'AT2040USB — دون تأكيد حديث'],
      CONFIRMED: ['جهاز الميكروفون المطبق عليه APO', 'AT2040USB']
    };
    function showAppliedDeviceState(state) {
      const copy = appliedDeviceCopy[state] || appliedDeviceCopy.NO_DATA;
      appliedDeviceCard.dataset.appliedDeviceState = state;
      appliedDeviceTitle.textContent = copy[0];
      appliedDeviceName.textContent = copy[1];
      appliedDeviceCheck.hidden = state !== 'CONFIRMED';
      appliedDeviceCard.setAttribute('aria-label', 'بطاقة الميكروفون المرتبط بـ APO — ' + copy[0] + '، ' + copy[1]);
    }
    appliedDeviceStatePreview.addEventListener('change', () => showAppliedDeviceState(appliedDeviceStatePreview.value));
    showAppliedDeviceState(appliedDeviceStatePreview.value);
    
    const txStatusCard = document.getElementById('tx-status-card');
    const rxStatusCard = document.getElementById('rx-status-card');
    const txStatusValue = document.getElementById('tx-status-value');
    const rxStatusValue = document.getElementById('rx-status-value');
    const txStatePreview = document.getElementById('tx-state-preview');
    const rxStatePreview = document.getElementById('rx-state-preview');
    function showStreamState(direction, state) {
      const isTx = direction === 'TX';
      const card = isTx ? txStatusCard : rxStatusCard;
      const value = isTx ? txStatusValue : rxStatusValue;
      const freshText = isTx ? 'توجد حزم TX حديثة' : 'توجد حزم RX حديثة';
      const staleText = isTx ? 'لا توجد حزم TX حديثة' : 'لا توجد حزم RX حديثة';
      card.dataset.streamState = state;
      value.textContent = state === 'FRESH' ? freshText : staleText;
      card.setAttribute('aria-label', (isTx ? 'بطاقة الإرسال TX — ' : 'بطاقة الاستقبال RX — ') + value.textContent);
    }
    txStatePreview.addEventListener('change', () => showStreamState('TX', txStatePreview.value));
    rxStatePreview.addEventListener('change', () => showStreamState('RX', rxStatePreview.value));
    showStreamState('TX', txStatePreview.value);
    showStreamState('RX', rxStatePreview.value);
  
    const apoReadinessCard = document.getElementById('apo-readiness-card');
    const apoReadinessValue = document.getElementById('apo-readiness-value');
    const apoReadinessPreview = document.getElementById('apo-readiness-state-preview');
    const apoReadinessCopy = {
      NOT_READY: 'APO غير جاهز',
      WAITING_AUDIO: 'جاهز؛ بانتظار تدفق الصوت',
      RECEIVING_FRAMES: 'يستقبل إطارات صوتية'
    };
    function showApoReadiness(state) {
      apoReadinessCard.dataset.readinessState = state;
      apoReadinessValue.textContent = apoReadinessCopy[state] || apoReadinessCopy.NOT_READY;
      apoReadinessCard.setAttribute('aria-label', 'بطاقة جاهزية APO — ' + apoReadinessValue.textContent);
    }
    apoReadinessPreview.addEventListener('change', () => showApoReadiness(apoReadinessPreview.value));
    showApoReadiness(apoReadinessPreview.value);
  
    const connectionQualityCard = document.getElementById('connection-quality-card');
    const connectionQualityValue = document.getElementById('connection-quality-value');
    const qualityStatePreview = document.getElementById('quality-state-preview');
    const qualityCopy = {
      GOOD: 'جيدة',
      INCOMPLETE: 'الاتصال غير مكتمل',
      INTERMITTENT: 'متقطعة',
      UNSTABLE: 'غير مستقرة'
    };
    function showConnectionQuality(state) {
      connectionQualityCard.dataset.qualityState = state;
      connectionQualityValue.textContent = qualityCopy[state] || qualityCopy.UNSTABLE;
      connectionQualityCard.setAttribute('aria-label', 'بطاقة جودة الاتصال — ' + connectionQualityValue.textContent);
    }
    qualityStatePreview.addEventListener('change', () => showConnectionQuality(qualityStatePreview.value));
    showConnectionQuality(qualityStatePreview.value);
  
  
  
  
    const applyStatePreview = document.getElementById('apply-state-preview');
    function showApplyPreviewState(state) {
      const labels = {
        HIDDEN: 'تطبيق المعالجة على الجهاز',
        READY_APPLY: 'تطبيق المعالجة على الجهاز',
        APPLYING: 'جارٍ تطبيق المعالجة…',
        READY_REMOVE: 'إزالة APO من هذا الميكروفون',
        BLOCKED_UNCERTAIN: 'حالة APO غير مؤكدة — تم إيقاف التطبيق'
      };
      applyButton.dataset.previewState = state;
      applyButton.textContent = labels[state] || labels.HIDDEN;
      applyButton.hidden = state === 'HIDDEN';
      applyButton.disabled = state === 'APPLYING' || state === 'BLOCKED_UNCERTAIN' || state === 'HIDDEN';
    }
    applyStatePreview.addEventListener('change', () => showApplyPreviewState(applyStatePreview.value));
    showApplyPreviewState(applyStatePreview.value);
  }


  let deviceInputs = [...document.querySelectorAll('input[name="device"]:not(:disabled)')];
  const verificationCard = document.getElementById('verification-card');
  const verificationStatePreview = document.getElementById('verification-state-preview');
  const refreshButton = document.getElementById('refresh-button');
  const deviceTotal = document.getElementById('device-total');
  if (previewMode) {
    const detectedDevices = document.querySelectorAll('#device-list .device-row').length;
    if (deviceTotal) deviceTotal.textContent = 'أجهزة ' + detectedDevices;
  }

  if (previewMode) {
    const verificationCopy = {
      INITIAL: ['لم يتم التحقق بعد', 'حدد ميكروفونًا لبدء فحص هويته وحالته'],
      VERIFYING: ['جارٍ التحقق من الجهاز', 'جارٍ التحميل والتحقق من هوية الميكروفون وحالته…'],
      APO_ATTACHING: ['جارٍ ربط الجهاز بـ APO', 'يجري تنفيذ عملية ربط APO بالميكروفون المحدد…'],
      APO_ATTACH_FAILED: ['فشل ربط الجهاز بـ APO', 'لم تكتمل عملية ربط APO بالميكروفون المحدد.'],
      VERIFIED: ['تم التحقق بنجاح', 'الجهاز جاهز للتطبيق'],
      FAILURE_DISCONNECTED: ['الميكروفون المحدد غير متصل', 'تم الاحتفاظ بالاختيار؛ ستُعاد قراءة حالة الجهاز عند عودته.'],
      FAILURE_TIMEOUT: ['تعذّر التحقق من الجهاز', 'انتهت مهلة التحقق دون استلام نتيجة من خدمة الفحص.'],
      FAILURE_INACTIVE: ['تعذّر التحقق من الجهاز', 'الجهاز موجود لكنه غير نشط حاليًا.'],
      FAILURE_ERROR: ['تعذّر التحقق من الجهاز', 'تعذّر تعداد أجهزة الالتقاط أو قراءة هوية الجهاز وحالته.']
    };
  
    function showVerificationState(state) {
      const copy = verificationCopy[state] || verificationCopy.FAILURE_ERROR;
      const visualState = state.startsWith('FAILURE_') || state === 'APO_ATTACH_FAILED' ? 'FAILURE' : state === 'APO_ATTACHING' ? 'VERIFYING' : state;
      const selected = deviceInputs.some(input => input.checked);
      const verifying = state === 'VERIFYING' || state === 'APO_ATTACHING';
      verificationCard.dataset.verificationState = visualState;
      verificationCard.querySelector('.verification-copy strong').textContent = copy[0];
      verificationCard.querySelector('.verification-copy span').textContent = copy[1];
      verificationCard.setAttribute('aria-label', 'بطاقة التحقق — ' + copy[0]);
      verificationStatePreview.value = state;
      deviceInputs.forEach(input => { input.disabled = verifying; });
      refreshButton.disabled = verifying;
      applyButton.hidden = !selected || (state !== 'VERIFIED' && state !== 'FAILURE_TIMEOUT');
      applyButton.disabled = state !== 'VERIFIED';
    }
  
    function updateSelection(nextState) {
      const selected = deviceInputs.filter(input => input.checked).length;
      if (selected === 0) showVerificationState('INITIAL');
      else if (nextState) showVerificationState(nextState);
      else showVerificationState(verificationStatePreview.value);
    }
  
    verificationStatePreview.addEventListener('change', () => showVerificationState(verificationStatePreview.value));
    deviceInputs.forEach(input => input.addEventListener('change', () => {
      if (input.checked) {
        deviceInputs.forEach(other => {
          if (other !== input) other.checked = false;
        });
      }
      updateSelection(input.checked ? 'VERIFYING' : 'INITIAL');
    }));
    updateSelection('INITIAL');
  } else {
    const detectedHeading = document.querySelector('.detected-heading strong');
    if (detectedHeading) detectedHeading.textContent = 'أجهزة الالتقاط النشطة في Windows';
    const deviceList = document.getElementById('device-list');
    const microphoneSymbolMarkup = deviceList.querySelector('.device-symbol')?.innerHTML || '';
    // Static device rows belong to the preview only. Real mode starts empty and
    // renders only endpoints returned by the Windows Core Audio bridge.
    deviceList.replaceChildren();
    deviceInputs = [];
    if (deviceTotal) deviceTotal.textContent = 'أجهزة 0';
    const bridge = window.chrome && window.chrome.webview &&
      window.chrome.webview.hostObjects
      ? window.chrome.webview.hostObjects.micBridge : null;
    let verificationState = 'INITIAL';
    let lastApoStatus = 'Unknown';
    let endpointStatus = null;
    let controlState = { GlobalEnabled: true, GlobalBypass: false, EndpointEnabled: true };
    let deviceRefreshBusy = false;
    let statusRefreshBusy = false;
    let operationBusy = false;

    function bridgeResponse(raw) {
      const response = JSON.parse(raw);
      if (!response || response.Success !== true) throw new Error(response?.Message || 'فشلت عملية الجسر.');
      return response.Data;
    }

    function setVerification(state, title, detail) {
      verificationState = state;
      const visualState = state.startsWith('FAILURE') || state === 'APO_ATTACH_FAILED'
        ? 'FAILURE'
        : state === 'APO_ATTACHING' ? 'VERIFYING' : state;
      verificationCard.dataset.verificationState = visualState;
      verificationCard.querySelector('.verification-copy strong').textContent = title;
      verificationCard.querySelector('.verification-copy span').textContent = detail;
      verificationCard.setAttribute('aria-label', 'بطاقة التحقق — ' + title);
    }

    function setApplyButton(status, identityVerified = false) {
      applyButton.hidden = true;
      applyButton.disabled = true;
      applyButton.dataset.previewState = 'HIDDEN';
      if (!selectedEndpointId || operationBusy) return;
      if (status === 'Verified') {
        applyButton.dataset.previewState = 'READY_REMOVE';
        applyButton.textContent = 'إزالة APO من هذا الميكروفون';
        applyButton.hidden = false;
        applyButton.disabled = false;
      } else if (status === 'NotApplied') {
        applyButton.dataset.previewState = 'READY_APPLY';
        applyButton.textContent = 'تطبيق المعالجة على الجهاز';
        applyButton.hidden = false;
        applyButton.disabled = false;
      } else if (identityVerified) {
        applyButton.dataset.previewState = 'BLOCKED_UNCERTAIN';
        applyButton.textContent = 'حالة APO غير مؤكدة — تم إيقاف التطبيق';
        applyButton.hidden = false;
        applyButton.disabled = true;
      }
    }

    async function verifySelectedEndpoint() {
      if (!bridge || !selectedEndpointId) return;
      setVerification('VERIFYING', 'جارٍ التحقق من الجهاز', 'يجري التأكد من وجود الميكروفون المحدد مرة واحدة بالضبط وأن حالته نشطة في Windows.');
      lastApoStatus = 'Unknown';
      setApplyButton('UNKNOWN');
      try {
        // Device identity/availability verification is independent from APO state.
        const deviceResult = bridgeResponse(await bridge.VerifyCaptureEndpointJson(selectedEndpointId));
        if (deviceResult.Status !== 'Verified') {
          const failures = {
            NotFound: ['الميكروفون المحدد غير متصل', 'لم يعد Endpoint ID المحدد موجودًا ضمن أجهزة الالتقاط في Windows.'],
            Inactive: ['الميكروفون المحدد غير نشط', 'الجهاز موجود لكنه ليس في حالة Active حاليًا.'],
            Duplicate: ['تعذّر التحقق من الجهاز', 'أعاد Windows أكثر من تطابق لهوية الميكروفون المحددة.']
          };
          const copy = failures[deviceResult.Status] || ['تعذّر التحقق من الجهاز', deviceResult.Detail || 'تعذّر تأكيد هوية الميكروفون وحالته.'];
          setVerification('FAILURE', copy[0], copy[1]);
          setApplyButton('UNKNOWN');
          return;
        }

        setVerification('VERIFIED', 'تم التحقق بنجاح', 'تم التعرف على الميكروفون النشط وتأكيد Endpoint ID؛ وهو جاهز لفحص حالة APO أو تطبيقه.');

        // APO verification remains a separate read-only result used only to choose
        // Apply/Remove. NotApplied must never downgrade successful device verification.
        try {
          const apoResult = bridgeResponse(await bridge.VerifyEndpointJson(selectedEndpointId));
          lastApoStatus = apoResult.Status || 'Inconsistent';
        } catch (apoError) {
          lastApoStatus = 'Inconsistent';
        }
        setApplyButton(lastApoStatus, true);
      } catch (error) {
        lastApoStatus = 'Unknown';
        setVerification('FAILURE', 'تعذّر التحقق من الجهاز', error.message);
        setApplyButton('UNKNOWN');
      }
    }

    function showNoSelectedRuntime() {
      endpointStatus = null;
      const statusCard = document.querySelector('#status-panel .status-card');
      statusCard.dataset.statusState = 'NO_SELECTION';
      statusCard.querySelector('.connected-label').textContent = 'لا يوجد جهاز';
      statusCard.querySelector('.status-message strong').textContent = 'لا يوجد ميكروفون محدد';
      statusCard.querySelector('.status-message span').textContent = 'اختر ميكروفونًا من تبويب اختيار الأجهزة.';
      const applied = document.getElementById('applied-device-card');
      applied.dataset.appliedDeviceState = 'NO_DATA';
      document.getElementById('applied-device-title').textContent = 'جهاز الميكروفون المطبق عليه APO';
      document.getElementById('applied-device-name').textContent = 'لا توجد بيانات جهاز حديثة';
      document.getElementById('applied-device-check').hidden = true;
      [['tx-status-card','tx-status-value'],['rx-status-card','rx-status-value']].forEach(([cardId,valueId]) => {
        document.getElementById(cardId).dataset.streamState = 'STALE';
        document.getElementById(valueId).textContent = 'لا توجد بيانات حديثة';
      });
      document.getElementById('apo-readiness-card').dataset.readinessState = 'NOT_READY';
      document.getElementById('apo-readiness-value').textContent = 'APO غير جاهز';
      document.getElementById('connection-quality-card').dataset.qualityState = 'INCOMPLETE';
      document.getElementById('connection-quality-value').textContent = 'الاتصال غير مكتمل';
      updateProcessingButton(false, false);
    }

    function updateProcessingButton(runtimeReady, endpointEnabled) {
      const button = document.getElementById('stop-processing-button');
      const label = button.querySelector('.processing-stop-label');
      const icon = button.querySelector('.processing-pause-icon');
      const ready = Boolean(selectedEndpointId && runtimeReady);
      button.disabled = !ready || operationBusy;
      button.dataset.processingState = ready ? (endpointEnabled ? 'PAUSE' : 'PLAY') : 'WAITING_FOR_APO';
      button.classList.toggle('is-play', ready && !endpointEnabled);
      icon.hidden = !ready;
      label.textContent = !ready
        ? 'بانتظار التحقق من ارتباط الميكروفون بمحرك APO'
        : endpointEnabled
          ? 'إيقاف المعالجة لهذا المايك وتمرير الصوت الأصلي'
          : 'تشغيل المعالجة لهذا المايك';
      button.title = !ready
        ? 'يتطلب التشغيل تأكيدًا حديثًا لارتباط الميكروفون الحالي بـ APO.'
        : endpointEnabled
          ? 'إيقاف المعالجة لهذا الميكروفون فقط وتمرير الصوت الأصلي.'
          : 'تشغيل المعالجة لهذا الميكروفون فقط.';
      icon.innerHTML = endpointEnabled
        ? '<path d="M8 5v14M16 5v14" />'
        : '<path d="M5 3L21 12L5 21Z" fill="currentColor" stroke="none" />';
      button.setAttribute('aria-label', label.textContent);
    }

    function updateGlobalBypass() {
      document.querySelectorAll('#bypass-switch').forEach(button => {
        button.disabled = operationBusy;
        button.setAttribute('aria-pressed', String(Boolean(controlState.GlobalBypass)));
        button.classList.toggle('is-on', Boolean(controlState.GlobalBypass));
        const label = button.querySelector('span');
        if (label) label.textContent = controlState.GlobalBypass
          ? 'التجاوز العام مفعّل — الصوت الأصلي لجميع الأجهزة'
          : 'إيقاف المعالجة مؤقتًا لجميع الأجهزة';
      });
    }

    function renderRuntimeStatus(data) {
      endpointStatus = data;
      const statusCard = document.querySelector('#status-panel .status-card');
      const connected = data.Fresh && data.connected === '1';
      const state = data.Fresh ? String(data.state || 'STALE') : 'STALE';
      const statusCopy = {
        WAITING_FOR_APO: ['بانتظار APO','جارٍ انتظار تهيئة APO','لم يصل تأكيد جاهزية مسار المعالجة بعد.'],
        IDLE: ['جاهز','APO جاهز — IDLE','المسار جاهز وينتظر وصول إطارات الصوت.'],
        PROCESSING: ['متصل','المعالجة نشطة','الصوت يمر عبر مسار المعالجة الحالي.'],
        RECOVERING: ['استعادة','RECOVERING','يجري استعادة اتصال مسار المعالجة.'],
        FALLBACK: ['وضع احتياطي','FALLBACK','الصوت يعمل عبر مسار احتياطي دون تأكيد المعالجة المعتادة.'],
        BYPASS: ['BYPASS','المعالجة متجاوزة','يمر الصوت الأصلي دون مؤثرات المعالجة.'],
        DISABLED: ['متوقف','DISABLED','محرك المعالجة متوقف حاليًا.'],
        STALE: ['بيانات قديمة','STALE','لا توجد بيانات حالة حديثة؛ لا يمكن تأكيد النشاط الحالي.']
      };
      const copy = statusCopy[state] || statusCopy.STALE;
      statusCard.dataset.statusState = state;
      statusCard.querySelector('.connected-label').textContent = connected ? 'متصل' : copy[0];
      statusCard.querySelector('.status-message strong').textContent = copy[1];
      statusCard.querySelector('.status-message span').textContent = copy[2];
      statusCard.setAttribute('aria-label', 'بطاقة الحالة — ' + copy[1]);

      // Runtime status alone cannot replace the CLI's read-only registry,
      // endpoint-binding and APO-object verification.
      const confirmed = Boolean(verificationState === 'VERIFIED' && lastApoStatus === 'Verified' &&
        data.RuntimeReady && data.EndpointMatches && data.endpointId === selectedEndpointId);
      const applied = document.getElementById('applied-device-card');
      applied.dataset.appliedDeviceState = confirmed ? 'CONFIRMED' : (data.EndpointMatches && data.Available ? 'REPORTED' : 'NO_DATA');
      document.getElementById('applied-device-title').textContent = confirmed
        ? 'جهاز الميكروفون المطبق عليه APO' : 'آخر معرّف جهاز أبلغ عنه APO';
      document.getElementById('applied-device-name').textContent = confirmed
        ? (selectedEndpointName || selectedEndpointId)
        : data.EndpointMatches && data.Available ? (selectedEndpointName || selectedEndpointId) + ' — دون تأكيد تشغيل حديث'
          : 'لا توجد بيانات جهاز حديثة';
      document.getElementById('applied-device-check').hidden = !confirmed;

      const txFresh = Boolean(data.SendRecent);
      const rxFresh = Boolean(data.ReceiveRecent);
      document.getElementById('tx-status-card').dataset.streamState = txFresh ? 'FRESH' : 'STALE';
      document.getElementById('tx-status-value').textContent = txFresh ? (String(data.tx || '0') + ' حزمة TX حديثة') : 'لا توجد حزم TX حديثة';
      document.getElementById('rx-status-card').dataset.streamState = rxFresh ? 'FRESH' : 'STALE';
      document.getElementById('rx-status-value').textContent = rxFresh ? (String(data.rx || '0') + ' حزمة RX حديثة') : 'لا توجد حزم RX حديثة';

      const apoState = data.ApoReady ? (data.InputReady ? 'RECEIVING_FRAMES' : 'WAITING_AUDIO') : 'NOT_READY';
      document.getElementById('apo-readiness-card').dataset.readinessState = apoState;
      document.getElementById('apo-readiness-value').textContent = apoState === 'RECEIVING_FRAMES'
        ? 'يستقبل إطارات صوتية' : apoState === 'WAITING_AUDIO' ? 'جاهز؛ بانتظار تدفق الصوت' : 'APO غير جاهز';
      const quality = data.WaveActive ? 'GOOD' : !data.Fresh ? 'UNSTABLE' : 'INCOMPLETE';
      document.getElementById('connection-quality-card').dataset.qualityState = quality;
      document.getElementById('connection-quality-value').textContent =
        quality === 'GOOD' ? 'جيدة' : quality === 'UNSTABLE' ? 'غير مستقرة' : 'الاتصال غير مكتمل';
      updateProcessingButton(confirmed, Boolean(data.endpointEnabled === '1'));
    }

    async function refreshRuntimeStatus() {
      if (!bridge || statusRefreshBusy) return;
      statusRefreshBusy = true;
      try {
        // Global BYPASS is independent of endpoint selection and must remain
        // visible and controllable even when no microphone is selected.
        controlState = bridgeResponse(await bridge.GetControlStateJson(selectedEndpointId || null));
        updateGlobalBypass();
        if (!selectedEndpointId) {
          showNoSelectedRuntime();
          return;
        }
        const data = bridgeResponse(await bridge.GetEndpointStatusJson(selectedEndpointId));
        renderRuntimeStatus(data);
        const verifiedRuntime = Boolean(verificationState === 'VERIFIED' && lastApoStatus === 'Verified' &&
          data.RuntimeReady && data.EndpointMatches && data.endpointId === selectedEndpointId);
        updateProcessingButton(verifiedRuntime, Boolean(controlState.EndpointEnabled));
      } catch (error) {
        const statusCard = document.querySelector('#status-panel .status-card');
        statusCard.dataset.statusState = 'STALE';
        statusCard.querySelector('.connected-label').textContent = 'بيانات غير متاحة';
        statusCard.querySelector('.status-message strong').textContent = 'تعذرت قراءة حالة APO';
        statusCard.querySelector('.status-message span').textContent = error.message;
        updateProcessingButton(false, false);
      } finally {
        statusRefreshBusy = false;
      }
    }
    let selectedEndpointId = null;
    let selectedEndpointName = null;
    let selectedEndpointWasActive = false;

    function showDeviceReadError(message) {
      // Never leave stale or HTML preview devices visible after a real Windows
      // enumeration failure. Keep the endpoint ID internally for reconnection.
      deviceList.replaceChildren();
      deviceInputs = [];
      if (deviceTotal) deviceTotal.textContent = 'أجهزة 0';
      if (selectedEndpointId) {
        selectedEndpointWasActive = false;
        setVerification('FAILURE_DISCONNECTED', 'تعذّر تعداد أجهزة الالتقاط', message);
        setApplyButton('UNKNOWN');
        showNoSelectedRuntime();
      } else {
        verificationCard.dataset.verificationState = 'FAILURE';
        verificationCard.querySelector('.verification-copy strong').textContent = 'تعذّر تعداد أجهزة الالتقاط';
        verificationCard.querySelector('.verification-copy span').textContent = message;
        verificationCard.setAttribute('aria-label', 'تعذّر تعداد أجهزة الالتقاط');
      }
    }

    function renderCaptureDevices(devices) {
      deviceList.replaceChildren();
      const activeDevices = devices.filter(device => (Number(device.StateCode) & 1) !== 0);
      activeDevices.forEach((device, index) => {
        const row = document.createElement('label');
        row.className = 'device-row';
        const input = document.createElement('input');
        input.type = 'checkbox';
        input.name = 'device';
        input.disabled = operationBusy;
        input.value = String(index);
        input.dataset.endpointId = device.EndpointId;
        const fakeCheck = document.createElement('span');
        fakeCheck.className = 'fake-check';
        fakeCheck.setAttribute('aria-hidden', 'true');
        const symbol = document.createElement('span');
        symbol.className = 'device-symbol';
        symbol.innerHTML = microphoneSymbolMarkup;
        const copy = document.createElement('span');
        copy.className = 'device-copy';
        const name = document.createElement('strong');
        name.textContent = device.Name || 'Microphone';
        const detail = document.createElement('small');
        detail.textContent = 'Windows Recording Device';
        copy.append(name, detail);
        const state = document.createElement('span');
        state.className = 'device-state';
        const dot = document.createElement('i');
        state.append(dot, document.createTextNode(' نشط'));
        row.append(input, fakeCheck, symbol, copy, state);
        deviceList.appendChild(row);
      });
      deviceInputs = [...deviceList.querySelectorAll('input[name="device"]')];
      if (deviceTotal) deviceTotal.textContent = 'أجهزة ' + activeDevices.length;
      if (selectedEndpointId) {
        const retained = deviceInputs.find(input => input.dataset.endpointId === selectedEndpointId);
        if (retained) {
          retained.checked = true;
          selectedEndpointName = retained.closest('.device-row')?.querySelector('.device-copy strong')?.textContent || selectedEndpointName;
        }
      } else {
        verificationCard.dataset.verificationState = 'INITIAL';
        verificationCard.querySelector('.verification-copy strong').textContent = 'لم يتم اختيار جهاز';
        verificationCard.querySelector('.verification-copy span').textContent = 'اختر ميكروفونًا من القائمة لعرض حالته.';
      }
      verificationCard.setAttribute('aria-label', verificationCard.querySelector('.verification-copy strong').textContent);
    }

    async function refreshCaptureDevices() {
      if (!bridge || deviceRefreshBusy || operationBusy) {
        if (!bridge) showDeviceReadError('لم يتم تهيئة جسر Windows بين الواجهة والتطبيق.');
        return;
      }
      deviceRefreshBusy = true;
      refreshButton.disabled = true;
      try {
        const response = bridgeResponse(await bridge.GetCaptureDevicesJson());
        if (!Array.isArray(response)) throw new Error('لم تُرجع خدمة Windows قائمة أجهزة صالحة.');
        renderCaptureDevices(response);
        const selectedIsActive = Boolean(selectedEndpointId &&
          deviceInputs.some(input => input.dataset.endpointId === selectedEndpointId));
        if (selectedEndpointId && !selectedIsActive) {
          selectedEndpointWasActive = false;
          setVerification('FAILURE_DISCONNECTED', 'الميكروفون المحدد غير نشط',
            (selectedEndpointName || 'الميكروفون المحدد') + ' — تم الاحتفاظ بالاختيار؛ ستُعاد قراءته عند عودته كجهاز نشط.');
          setApplyButton('UNKNOWN');
          showNoSelectedRuntime();
        } else if (selectedEndpointId) {
          if (!selectedEndpointWasActive) {
            selectedEndpointWasActive = true;
            await verifySelectedEndpoint();
          }
        }
        await refreshRuntimeStatus();
      } catch (error) {
        showDeviceReadError('تعذرت قراءة قائمة الأجهزة من Windows: ' + error.message);
      } finally {
        refreshButton.disabled = false;
        deviceRefreshBusy = false;
      }
    }

    deviceList.addEventListener('change', async event => {
      const input = event.target;
      if (!input || input.name !== 'device') return;
      if (input.checked) {
        deviceInputs.forEach(other => { if (other !== input) other.checked = false; });
        selectedEndpointId = input.dataset.endpointId;
        selectedEndpointWasActive = true;
        selectedEndpointName = input.closest('.device-row')?.querySelector('.device-copy strong')?.textContent || null;
        endpointStatus = null;
        await verifySelectedEndpoint();
        await refreshRuntimeStatus();
      } else {
        selectedEndpointId = null;
        selectedEndpointName = null;
        selectedEndpointWasActive = false;
        lastApoStatus = 'Unknown';
        setVerification('INITIAL', 'لم يتم اختيار جهاز', 'اختر ميكروفونًا من القائمة لعرض حالته.');
        setApplyButton('UNKNOWN');
        showNoSelectedRuntime();
      }
    });

    applyButton.addEventListener('click', async () => {
      if (!selectedEndpointId || operationBusy) return;
      const operation = lastApoStatus === 'Verified' ? 'detach' : lastApoStatus === 'NotApplied' ? 'attach' : null;
      if (!operation) return;
      operationBusy = true;
      applyButton.disabled = true;
      refreshButton.disabled = true;
      deviceInputs.forEach(input => { input.disabled = true; });
      updateProcessingButton(false, false);
      if (operation === 'attach') {
        applyButton.dataset.previewState = 'APPLYING';
        applyButton.textContent = 'جارٍ تطبيق المعالجة…';
        applyButton.hidden = false;
        applyButton.disabled = true;
        setVerification('APO_ATTACHING', 'جارٍ ربط الجهاز بـ APO', 'يجري تنفيذ عملية ربط APO بالميكروفون المحدد. قد يظهر طلب صلاحيات المسؤول.');
      } else {
        setVerification('VERIFYING', 'جارٍ إزالة APO', 'قد يظهر طلب صلاحيات المسؤول لإتمام العملية.');
      }
      try {
        const started = bridgeResponse(await bridge.BeginEndpointOperationJson(operation, selectedEndpointId));
        let operationProgress;
        do {
          await new Promise(resolve => window.setTimeout(resolve, 150));
          operationProgress = bridgeResponse(await bridge.GetEndpointOperationJson(started));
        } while (!operationProgress.Completed);
        if (operationProgress.Error) throw new Error(operationProgress.Error);
        const result = operationProgress.Result;
        if (!result) throw new Error('The endpoint operation returned no result.');
        await verifySelectedEndpoint();
        if (operation === 'attach' && !result.Success && lastApoStatus !== 'Verified') {
          setVerification('APO_ATTACH_FAILED', 'فشل ربط الجهاز بـ APO',
            result.ElevationCancelled ? 'تم إلغاء طلب صلاحيات المسؤول؛ لم يتم ربط APO.' : (result.Message || 'لم تكتمل عملية ربط APO.'));
        } else if (!result.Success && lastApoStatus !== 'Verified') {
          setVerification('FAILURE', result.ElevationCancelled ? 'تم إلغاء العملية' : 'فشلت العملية', result.Message || 'لم تكتمل العملية.');
        }
        await refreshRuntimeStatus();
      } catch (error) {
        if (operation === 'attach') {
          try { await verifySelectedEndpoint(); } catch (_) { /* Preserve the operation failure below. */ }
          if (lastApoStatus !== 'Verified') {
            setVerification('APO_ATTACH_FAILED', 'فشل ربط الجهاز بـ APO', error.message || 'تعذّر إكمال عملية الربط.');
          }
        } else {
          setVerification('FAILURE', 'تعذّر تنفيذ العملية', error.message);
        }
        setApplyButton('UNKNOWN');
      } finally {
        operationBusy = false;
        deviceInputs.forEach(input => { input.disabled = false; });
        refreshButton.disabled = false;
        setApplyButton(lastApoStatus, verificationState === 'VERIFIED' || verificationState === 'APO_ATTACH_FAILED');
        await refreshCaptureDevices();
        await refreshRuntimeStatus();
      }
    });

    document.getElementById('stop-processing-button').addEventListener('click', async () => {
      if (!selectedEndpointId || operationBusy || !endpointStatus?.RuntimeReady) return;
      operationBusy = true;
      updateProcessingButton(false, false);
      try {
        const enabled = !(controlState.EndpointEnabled === true);
        controlState = bridgeResponse(await bridge.SetEndpointProcessingJson(selectedEndpointId, enabled));
        await refreshRuntimeStatus();
      } catch (error) {
        setVerification('FAILURE', 'تعذر تغيير حالة المعالجة', error.message);
      } finally {
        operationBusy = false;
        await refreshRuntimeStatus();
      }
    });

    document.querySelectorAll('#bypass-switch').forEach(button => button.addEventListener('click', async () => {
      if (operationBusy) return;
      operationBusy = true;
      updateGlobalBypass();
      try {
        controlState = bridgeResponse(await bridge.SetGlobalBypassJson(!controlState.GlobalBypass));
        updateGlobalBypass();
      } catch (error) {
        setVerification('FAILURE', 'تعذر تغيير BYPASS العام', error.message);
      } finally {
        operationBusy = false;
        updateGlobalBypass();
      }
    }));

    function playRefreshFeedback() {
      refreshButton.classList.remove('is-refreshing');
      void refreshButton.offsetWidth;
      refreshButton.classList.add('is-refreshing');
      const label = refreshButton.querySelector('span');
      label.textContent = 'تم التحديث';
      window.setTimeout(() => {
        label.textContent = 'تحديث القائمة';
        refreshButton.classList.remove('is-refreshing');
      }, 1000);
    }

    refreshButton.addEventListener('click', () => {
      playRefreshFeedback();
      refreshCaptureDevices();
    });
    refreshCaptureDevices();
    window.setInterval(refreshCaptureDevices, 2500);
    window.setInterval(refreshRuntimeStatus, 1000);

    const statusCard = document.querySelector('#status-panel .status-card');
    if (statusCard) {
      statusCard.dataset.statusState = 'NO_SELECTION';
      statusCard.querySelector('.connected-label').textContent = 'لا يوجد جهاز';
      statusCard.querySelector('.status-message strong').textContent = 'لا يوجد ميكروفون محدد';
      statusCard.querySelector('.status-message span').textContent = 'اختر ميكروفونًا من تبويب اختيار الأجهزة.';
      statusCard.setAttribute('aria-label', 'بطاقة الحالة — لا يوجد ميكروفون محدد');
    }

    const appliedDeviceCard = document.getElementById('applied-device-card');
    if (appliedDeviceCard) {
      appliedDeviceCard.dataset.appliedDeviceState = 'NO_DATA';
      const appliedCheck = document.getElementById('applied-device-check');
      if (appliedCheck) appliedCheck.hidden = true;
    }

    [['tx-status-card', 'tx-status-value', 'لا توجد بيانات TX حديثة'],
     ['rx-status-card', 'rx-status-value', 'لا توجد بيانات RX حديثة']].forEach(([cardId, valueId, label]) => {
      const card = document.getElementById(cardId);
      const value = document.getElementById(valueId);
      if (card && value) {
        card.dataset.streamState = 'STALE';
        value.textContent = label;
      }
    });

    const qualityCard = document.getElementById('connection-quality-card');
    const qualityValue = document.getElementById('connection-quality-value');
    if (qualityCard && qualityValue) {
      qualityCard.dataset.qualityState = 'INCOMPLETE';
      qualityValue.textContent = 'الاتصال غير مكتمل';
    }

    const readinessCard = document.getElementById('apo-readiness-card');
    const readinessValue = document.getElementById('apo-readiness-value');
    if (readinessCard && readinessValue) {
      readinessCard.dataset.readinessState = 'NOT_READY';
      readinessValue.textContent = 'APO غير جاهز';
    }

    const stopProcessingButton = document.getElementById('stop-processing-button');
    if (stopProcessingButton) {
      stopProcessingButton.disabled = true;
      stopProcessingButton.title = 'يتطلب التشغيل تأكيدًا حديثًا لارتباط الميكروفون الحالي بـ APO.';
    }

    applyButton.hidden = true;
    applyButton.disabled = true;
    refreshButton.removeAttribute('title');
  }


  if (previewMode) {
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
  } else {
    // Real-mode BYPASS is wired to the ProgramData global control file below.
  }

  if (previewMode) {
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
  
  } else {
    // Real-mode Apply/Remove is wired to MicBridgeClean by the endpoint bridge.
  }
})();