(function () {
  'use strict';
  // Pure helpers, exposed for the JS tests (tests/js) — hoisted function declarations below.
  window.OrgDonPortalUtil = { prayers: prayers };
  const cfg = window.ORGDON_PORTAL; const root = document.getElementById('orgdon-portal');
  if (!cfg || !root) return;
  const $ = (sel) => root.querySelector(sel);
  const KEY = 'orgdon_portal_token';

  // 1) token: from server-rendered config (URL) → sessionStorage; strip it from the address bar
  let token = cfg.token || sessionStorage.getItem(KEY) || '';
  if (cfg.token) { sessionStorage.setItem(KEY, cfg.token); }
  if (location.search) history.replaceState(null, '', location.pathname);
  let ctx = null; let lpId = null; let pollTimer = null; let pollUntil = 0;

  function show(view) { root.querySelectorAll('[data-view]').forEach((el) => { el.hidden = el.dataset.view !== view; }); }
  function msg(text, kind) {
    const m = $('[data-role=msg]'); m.textContent = text || ''; m.hidden = !text;
    m.className = 'orgdon-msg-box' + (kind ? ' orgdon-msg-' + kind : '');
  }
  function invalid(text) { $('[data-role=invalid-text]').textContent = text || cfg.invalidMsg; sessionStorage.removeItem(KEY); show('invalid'); }
  function money(n) { return Number(n).toFixed(2); }

  async function post(action, data) {
    const fd = new FormData(); fd.append('action', 'org_portal_' + action); fd.append('nonce', cfg.nonce); fd.append('token', token);
    Object.entries(data || {}).forEach(([k, v]) => fd.append(k, v));
    let r, j = {};
    try { r = await fetch(cfg.ajaxUrl, { method: 'POST', body: fd, credentials: 'same-origin' }); j = await r.json(); }
    catch (e) { return { success: false, data: { message: 'אירעה שגיאה בתקשורת. בדקו את החיבור ונסו שוב.' } }; }
    return j;
  }

  // 2) load context
  async function load(verifyCode) {
    if (!token) return invalid();
    const j = await post('context', verifyCode ? { verifyCode } : {});
    if (j.success) { ctx = j.data; return renderMain(); }
    const d = j.data || {};
    if (d.verify) { $('[data-role=verify-text]').textContent = d.message; show('verify'); return; }
    if (d.invalid) return invalid(d.message);
    invalid(d.message);
  }

  function cardText() {
    if (!ctx.last4) return 'כרטיס שנשמר';
    return '****' + ctx.last4 + (ctx.exp ? ', תוקף ' + ctx.exp : '');
  }

  /** Which prayers a frequency charges (Salesforce API values). */
  function prayers(f) {
    return { shacharit: f === 'TwiceDaily' || f === 'OnceDaily', mincha: f === 'TwiceDaily' || f === 'MinchaOnly' };
  }
  /** Summary rows: "סכום לשחרית" / "סכום למנחה" according to the frequency. */
  function renderAmounts() {
    const inc = prayers(ctx.frequencyCode);
    ['shacharit', 'mincha'].forEach((p) => {
      const on = inc[p] && ctx[p + 'Amount'] != null;
      $('[data-role=' + p + '-row]').hidden = !on;
      if (on) $('[data-role=' + p + '-amount]').textContent = money(ctx[p + 'Amount']);
    });
  }

  function renderMain() {
    $('[data-role=first-name]').textContent = ctx.firstName || '';
    renderAmounts();
    $('[data-role=frequency]').textContent = ctx.frequency;
    $('[data-role=card]').textContent = cardText();
    $('[data-role=contact]').textContent = cfg.contactLine;
    $('[data-role=card-diners-wrap]').hidden = !ctx.diners;
    show('main');
  }

  // 3) verify (optional feature B6.9.6)
  root.querySelector('.orgdon-verify').addEventListener('submit', (e) => {
    e.preventDefault(); const v = $('#orgdon-verify-code').value.replace(/\D/g, '');
    if (v.length !== 4) { $('[data-role=verify-text]').textContent = 'נא להקליד 4 ספרות.'; return; }
    load(v);
  });

  // 4) card replacement (amount changes go through the office: no amount controls on this page)
  const frameWrap = $('[data-role=card-frame-wrap]'); const frame = $('[data-role=card-frame]');
  const dinersBox = $('[data-role=card-diners]');   // shown only when Salesforce has a Diners terminal (ctx.diners)
  $('[data-role=card-start]').addEventListener('click', async (e) => {
    const btn = e.currentTarget; msg('');
    btn.disabled = true;
    const j = await post('card', dinersBox.checked ? { diners: '1' } : {});
    btn.disabled = false;
    if (!j.success) { if (j.data && j.data.invalid) return invalid(j.data.message); msg((j.data && j.data.message) || 'לא ניתן לטעון כעת את טופס התשלום.', 'error'); return; }
    lpId = j.data.lpId; frame.src = j.data.url; frameWrap.hidden = false; btn.hidden = true;
    dinersBox.disabled = true;   // the open card page belongs to the chosen terminal
  });

  window.addEventListener('message', (ev) => {
    // the return page is served from our own origin inside the Cardcom iframe
    if (ev.origin !== cfg.selfOrigin || ev.source !== frame.contentWindow) return;
    const d = ev.data || {};
    if (d.type !== 'orgdon-cardcom' || !lpId) return;
    frameWrap.hidden = true; frame.src = 'about:blank';
    if (d.status !== 'ok') return cardFailed();
    $('[data-role=card-wait]').hidden = false;
    pollUntil = Date.now() + 60000; poll();
  });

  async function poll() {
    clearTimeout(pollTimer);
    const j = await post('card_status', { lpId });
    if (j.success && j.data.status === 'Completed') return cardDone(j.data);
    if (j.success && (j.data.status === 'Failed' || j.data.status === 'Expired')) return cardFailed();
    if (j.data && j.data.invalid) return invalid(j.data.message);
    if (Date.now() > pollUntil) {
      $('[data-role=card-wait]').hidden = true;
      msg('הבדיקה נמשכת יותר מהרגיל. אם הכרטיס נשמר, תקבלו אישור בהמשך. אפשר לרענן את הדף בעוד מספר דקות.', 'info');
      return;
    }
    pollTimer = setTimeout(poll, 3000);
  }
  function cardDone(d) {
    const last4 = d.last4;
    $('[data-role=card-wait]').hidden = true; lpId = null;
    if (last4) { ctx.last4 = last4; ctx.exp = null; }
    $('[data-role=card]').textContent = last4 ? '****' + last4 : 'כרטיס חדש';
    // refresh the summary with the amounts Salesforce returns (unchanged by a card replacement)
    if (d.shacharitAmount != null) ctx.shacharitAmount = Number(d.shacharitAmount);
    if (d.minchaAmount != null) ctx.minchaAmount = Number(d.minchaAmount);
    renderAmounts();
    msg(last4 ? 'פרטי הכרטיס עודכנו בהצלחה. החיוב הבא יתבצע בכרטיס המסתיים ב-' + last4 + '.'
              : 'פרטי הכרטיס עודכנו בהצלחה. החיוב הבא יתבצע בכרטיס החדש.', 'ok');
    $('[data-role=card-start]').hidden = false; dinersBox.disabled = false;
  }

  function cardFailed() {
    $('[data-role=card-wait]').hidden = true; lpId = null;
    msg('פרטי הכרטיס לא נקלטו והכרטיס הקודם נשאר בתוקף. ניתן לנסות שוב.', 'error');
    $('[data-role=card-start]').hidden = false; dinersBox.disabled = false;
  }

  load();
})();
