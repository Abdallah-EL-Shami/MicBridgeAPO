(() => {
  if (!window.chrome || !window.chrome.webview) return;

  const send = (message) => window.chrome.webview.postMessage(message);

  document.addEventListener('click', (event) => {
    const control = event.target.closest('.window-control');
    if (!control) return;
    event.preventDefault();
    event.stopPropagation();
    if (control.classList.contains('minimize-control')) send('minimize');
    if (control.classList.contains('close-control')) send('close');
  }, true);

  document.addEventListener('mousedown', (event) => {
    const titlebar = event.target.closest('.titlebar');
    if (!titlebar || event.target.closest('.window-control')) return;
    if (event.button === 0) send('begin-drag');
  }, true);
})();