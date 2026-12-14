// node --test wordpress/org-donations/tests/js/donation-form.test.mjs — checks the pure helpers of assets/donation-form.js (estimate, Israeli ID, phone)
// and assets/donor-portal.js (no amount controls).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../assets/donation-form.js', import.meta.url), 'utf8');
const window = {};
vm.runInNewContext(src, { window, document: { getElementById: () => null } });
const { validId, perMonth, normPhone } = window.OrgDonUtil;

test('validId: check digit, padding, length', () => {
  assert.equal(validId('123456782'), true);
  assert.equal(validId('18'), true, 'left-padded to 000000018');
  assert.equal(validId('123456789'), false, 'TC05');
  assert.equal(validId('1234567890'), false);
});

test('perMonth: ~30.4 charges per month per included prayer', () => {
  assert.equal(perMonth(1, 1, 'TwiceDaily'), 61, 'spec section 1: about 61 ₪ a month at 1 ₪ Shacharit + Mincha');
  assert.equal(perMonth(1, 9, 'OnceDaily'), 30, 'רק שחרית: Mincha ignored');
  assert.equal(perMonth(9, 2, 'MinchaOnly'), 61, 'רק מנחה: Shacharit ignored');
  assert.equal(perMonth(3, 5, 'TwiceDaily'), 243);
});

test('perWeek and prayers: 7 charges a week per prayer', () => {
  const { perWeek, prayers } = window.OrgDonUtil;
  assert.equal(perWeek('TwiceDaily'), 14);
  assert.equal(perWeek('OnceDaily'), 7);
  assert.equal(perWeek('MinchaOnly'), 7);
  assert.deepEqual({ ...prayers('MinchaOnly') }, { shacharit: false, mincha: true });
  assert.deepEqual({ ...prayers('OnceDaily') }, { shacharit: true, mincha: false });
});

test('normPhone: same rules as PHP and Salesforce', () => {
  for (const p of ['0521234567', '052-123-4567', '+972 52 123 4567', '00972521234567', '521234567']) assert.equal(normPhone(p), '0521234567', p);
  assert.equal(normPhone('03-1234567'), '031234567');
  assert.equal(normPhone('+1 (470) 228-0495'), '+14702280495');
  assert.equal(normPhone('0044 7911 123456'), '+447911123456');
  assert.equal(normPhone('14702280495'), '+14702280495');
  assert.equal(normPhone('12345'), null);
  assert.equal(normPhone('+1234567890123456'), null);
  assert.equal(normPhone(''), null);
});

test('validAmount: 1–50, at most 2 decimals (checked before the card step)', () => {
  const { validAmount } = window.OrgDonUtil;
  for (const ok of ['1', '50', '3.5', '49.99']) assert.equal(validAmount(ok, 1, 50), true, ok);
  for (const bad of ['0', '51', '0.99', '3.333', '', 'abc', '-1']) assert.equal(validAmount(bad, 1, 50), false, bad);
});

const portalSrc = readFileSync(new URL('../../assets/donor-portal.js', import.meta.url), 'utf8');
const pwin = {};
vm.runInNewContext(portalSrc, { window: pwin, document: { getElementById: () => null } });

test('portal: no amount change controls (N130)', () => {
  assert.equal(pwin.OrgDonPortalUtil.amountPayload, undefined);
  assert.ok(!/org_portal_amount|post\('amount'|amount-form|_preset/.test(portalSrc));
});

test('portal: no stop-charges code left', () => {
  assert.ok(!/stop/i.test(portalSrc.replace(/stopPropagation/g, '')), 'donors stop only by phone');
});

test('amountError: above the maximum has its own message (ATA-6)', () => {
  const { amountError } = window.OrgDonUtil;
  assert.equal(amountError('26', 1, 25), 'הסכום המקסימלי הוא 25 ₪ ליום');
  assert.equal(amountError('0.5', 1, 25), 'סכום לא תקין – נא לבחור סכום בין 1 ל-25 ₪');
  assert.equal(amountError('abc', 1, 25), 'סכום לא תקין – נא לבחור סכום בין 1 ל-25 ₪');
});

test('normTaxId: same normalization as the server, so an unchanged ID never reopens the card page', () => {
  const { normTaxId } = window.OrgDonUtil;
  assert.equal(normTaxId('18'), '000000018');
  assert.equal(normTaxId(' 123-456-782 '), '123456782');
  assert.equal(normTaxId(''), '');
  assert.equal(normTaxId(undefined), '');
});

// --- Form behaviour with a minimal fake DOM (items 6 and 7): ID changed after the card page opened ---
function fakeForm() {
  const listeners = {};
  const el = (props = {}) => {
    const l = {};
    return Object.assign({ value: '', checked: false, hidden: false, disabled: false, textContent: '',
      addEventListener: (t, f) => { (l[t] = l[t] || []).push(f); }, fire: (t) => (l[t] || []).forEach((f) => f({ target: el })),
      setAttribute() {}, scrollIntoView() {}, closest: () => null }, props);
  };
  const inputs = {
    first_name: el({ value: 'ישראל' }), last_name: el({ value: 'ישראלי' }), email: el({ value: 'a@example.com' }),
    phone: el({ value: '0521234567' }), tax_id: el({ value: '123456782' }), terms: el({ checked: true }), same_amount: el(),
    shacharit_other: el(),
  };
  const taxListeners = [];
  inputs.tax_id.addEventListener = (t, f) => { if (t === 'input') taxListeners.push(f); };
  const freq = el({ value: 'OnceDaily' }), preset = el({ value: '3' });
  const form = {
    elements: inputs,
    querySelector: (q) => (q.includes('frequency') ? freq : q.includes('shacharit_preset') ? preset : q.includes('mincha_preset') ? null : el()),
    querySelectorAll: () => [],
    addEventListener: (t, f) => { listeners[t] = f; },
  };
  const nodes = { 'orgdon-form': form, 'orgdon-iframe': el({ src: '', contentWindow: {} }), 'orgdon-msg': el(),
    'orgdon-finish': el(), 'orgdon-continue': el() };
  return { form, inputs, nodes, listeners, preset, typeTax: (v) => { inputs.tax_id.value = v; taxListeners.forEach((f) => f()); } };
}

async function runForm(t, opts) {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const dom = fakeForm();
  const posts = [];
  let lpN = 0;
  const win = { ORGDON: { ajaxUrl: '/ajax', nonce: 'n', min: 1, max: 25, selfOrigin: 'https://www.example.org.il' },
    addEventListener: (t2, f) => { if (t2 === 'message') win.onMsg = f; }, matchMedia: () => ({ matches: false }) };
  win.parent = win;
  class FD { constructor() { this.m = {}; } append(k, v) { this.m[k] = v; } }
  const fetch = async (url, o) => {
    posts.push(o.body.m);
    if (o.body.m.action === 'org_donation_lp') { lpN++; return { json: async () => ({ success: true, data: { lpId: 'lp-' + lpN, url: 'https://cardcom/' + lpN, expiresAt: new Date(Date.now() + 20 * 60000).toISOString(), charged: !!win.lpCharged } }) }; }
    if (o.body.m.action === 'org_donation_status') return { json: async () => win.statusReplies.shift() };
    return { json: async () => win.submitReply };
  };
  const mkEl = () => {
    const e = { children: [], attrs: {}, className: '', textContent: '', append: (...c) => e.children.push(...c), remove() { e.removed = true; },
      setAttribute: (k, v) => { e.attrs[k] = v; }, addEventListener() {}, focus() {}, scrollIntoView() {} };
    return e;
  };
  const body = mkEl();
  dom.form.replaceChildren = (...c) => { dom.form.replaced = c; };
  win.lpCharged = opts && opts.charged;
  win.statusReplies = [];
  vm.runInNewContext(src, { window: win, document: { getElementById: (id) => dom.nodes[id] || null, querySelector: () => null,
    createElement: mkEl, body, addEventListener() {}, removeEventListener() {}, contains: () => false, activeElement: null },
    FormData: FD, fetch, Event: class {}, Date, setTimeout, clearTimeout, console });
  const flush = async () => { for (let i = 0; i < 30; i++) await Promise.resolve(); };
  const lpPosts = () => posts.filter((p) => p.action === 'org_donation_lp');
  // open the card page with the ID 123456782
  dom.nodes['orgdon-continue'].fire('click');
  await flush();
  return { dom, win, posts, lpPosts, flush, body };
}

test('ID changed after the card page opened: one new card page after ~1 s, with a short notice', async (t) => {
  const { dom, lpPosts, flush } = await runForm(t);
  assert.equal(lpPosts().length, 1);
  assert.equal(lpPosts()[0].tax_id, '123456782');
  dom.typeTax('1'); dom.typeTax('18');                 // typing: debounced
  t.mock.timers.tick(500);
  assert.equal(lpPosts().length, 1, 'nothing before the debounce ends');
  dom.typeTax('000000018');
  t.mock.timers.tick(999);
  assert.equal(lpPosts().length, 1);
  t.mock.timers.tick(1);
  assert.equal(dom.nodes['orgdon-msg'].textContent, 'מעדכנים את דף התשלום…');
  await flush();
  assert.equal(lpPosts().length, 2, 'new card page through ajax_lp');
  assert.equal(lpPosts()[1].tax_id, '000000018');
  assert.equal(dom.nodes['orgdon-iframe'].src, 'https://cardcom/2');
  assert.equal(dom.nodes['orgdon-msg'].textContent, '', 'notice cleared once loaded');
});

test('ID changed to an invalid value, or back to the same ID: no new card page', async (t) => {
  const { dom, lpPosts, flush } = await runForm(t);
  dom.typeTax('123456789');                            // bad check digit
  t.mock.timers.tick(1500); await flush();
  dom.typeTax('0123456782');                           // same ID once normalized
  t.mock.timers.tick(1500); await flush();
  assert.equal(lpPosts().length, 1);
  dom.typeTax('');                                     // cleared: Cardcom must show its own ID field again
  t.mock.timers.tick(1000); await flush();
  assert.equal(lpPosts().length, 2);
  assert.equal(lpPosts()[1].tax_id, '');
});

test('the Israeli ID is optional on the form', () => {
  assert.doesNotMatch(src, /נא להזין תעודת זהות/);
  assert.match(src, /if \(id && !validId\(id\)\) \{ setErr\('tax_id', 'מספר תעודת הזהות אינו תקין'\)/);
  const tpl = readFileSync(new URL('../../templates/form.php', import.meta.url), 'utf8');
  assert.match(tpl, /<label for="od-id">תעודת זהות<\/label>/);
  assert.doesNotMatch(tpl, /name="tax_id"[^>]*required/);
  assert.match(tpl, /קראתי ואני מסכים\/ה ל/);
  assert.match(tpl, /עם שמירת הכרטיס יבוצע החיוב הראשון בסכום שבחרת\./, 'N132: the first charge is made when the card is saved');
  assert.doesNotMatch(tpl, /לא יתבצע חיוב עכשיו/);
});

test('server says the ID no longer matches the card page: a new card page and "נא לאשר שוב את פרטי הכרטיס"', async (t) => {
  const { dom, win, posts, lpPosts, flush } = await runForm(t);
  win.submitReply = { success: false, data: { message: 'נא לאשר שוב את פרטי הכרטיס', renewCard: true, fields: { card: 'נא לאשר שוב את פרטי הכרטיס' } } };
  win.onMsg({ origin: 'https://www.example.org.il', source: dom.nodes['orgdon-iframe'].contentWindow, data: { type: 'orgdon-cardcom', status: 'ok' } });
  await flush();
  assert.equal(posts.filter((p) => p.action === 'org_donation_submit').length, 1);
  assert.equal(lpPosts().length, 2, 'new card page opened');
  assert.equal(dom.nodes['orgdon-iframe'].src, 'https://cardcom/2');
  assert.equal(dom.nodes['orgdon-msg'].textContent, 'נא לאשר שוב את פרטי הכרטיס');
});

test('the monthly estimate is not shown on the form', () => {
  const tpl = readFileSync(new URL('../../templates/form.php', import.meta.url), 'utf8');
  assert.ok(!tpl.includes('orgdon-estimate'), 'no estimate element in the template');
  assert.match(src, /if \(!el\) return;/, 'estimate() is a no-op without the element');
});

test('N132: amount changed while the card page is open: the page is closed, the next one charges the new amount', async (t) => {
  const { dom, lpPosts, flush } = await runForm(t);
  assert.equal(lpPosts().length, 1);
  assert.equal(dom.nodes['orgdon-iframe'].src, 'https://cardcom/1');
  dom.listeners.change({ target: { name: 'frequency', value: 'OnceDaily' } }); // no amount change: page stays
  assert.equal(dom.nodes['orgdon-iframe'].src, 'https://cardcom/1');
  dom.preset.value = '5';
  dom.listeners.change({ target: { name: 'shacharit_preset', value: '5' } });
  assert.equal(dom.nodes['orgdon-iframe'].src, 'about:blank', 'the old page would charge the old amount');
  assert.equal(dom.nodes['orgdon-msg'].textContent, 'הסכום השתנה. יש ללחוץ שוב על "המשך להזנת פרטי כרטיס".');
  dom.nodes['orgdon-continue'].fire('click');
  await flush();
  assert.equal(lpPosts().length, 2);
  assert.equal(dom.nodes['orgdon-iframe'].src, 'https://cardcom/2');
});

// --- N132: result of the first charge right after the card is saved ---
const modalOf = (body) => body.children[body.children.length - 1];
const modalTexts = (back) => back.children[0].children.map((c) => c.textContent);

test('N132: charge went through: thank-you with the amount, one status check', async (t) => {
  const { dom, win, posts, flush, body } = await runForm(t, { charged: true });
  win.submitReply = { success: true, data: { message: 'תודה! הוראת התרומה התקבלה.' } };
  win.statusReplies = [{ success: true, data: { status: 'Success', message: 'החיוב הראשון בסך 3.00 ₪ עבר בהצלחה. תודה! הוראת התרומה נקלטה.' } }];
  win.onMsg({ origin: 'https://www.example.org.il', source: dom.nodes['orgdon-iframe'].contentWindow, data: { type: 'orgdon-cardcom', status: 'ok' } });
  await flush();
  const st = posts.filter((p) => p.action === 'org_donation_status');
  assert.equal(st.length, 1);
  assert.equal(st[0].lp_id, 'lp-1');
  assert.equal(dom.form.replaced[0].textContent, 'החיוב הראשון בסך 3.00 ₪ עבר בהצלחה. תודה! הוראת התרומה נקלטה.');
  assert.deepEqual(modalTexts(modalOf(body)).slice(0, 2), ['תודה רבה!', 'החיוב הראשון בסך 3.00 ₪ עבר בהצלחה. תודה! הוראת התרומה נקלטה.']);
});

test('N132: delayed approval, then declined: "החיוב לא עבר בהצלחה" popup and a new card page', async (t) => {
  const { dom, win, posts, lpPosts, flush, body } = await runForm(t, { charged: true });
  win.submitReply = { success: true, data: { message: 'תודה! הוראת התרומה התקבלה.' } };
  win.statusReplies = [
    { success: true, data: { status: 'Pending', message: 'בבדיקה' } },
    { success: true, data: { status: 'Failed', message: 'החיוב לא עבר בהצלחה. ניתן לנסות שוב עם אותו כרטיס או עם כרטיס אחר.' } },
  ];
  win.onMsg({ origin: 'https://www.example.org.il', source: dom.nodes['orgdon-iframe'].contentWindow, data: { type: 'orgdon-cardcom', status: 'ok' } });
  await flush();
  assert.equal(dom.nodes['orgdon-msg'].textContent, 'בודקים את החיוב מול חברת האשראי…');
  t.mock.timers.tick(3000); await flush();
  assert.equal(posts.filter((p) => p.action === 'org_donation_status').length, 2);
  const texts = modalTexts(modalOf(body));
  assert.equal(texts[0], 'החיוב לא עבר בהצלחה');
  assert.equal(modalOf(body).children[0].attrs.role, 'alertdialog');
  assert.equal(dom.form.replaced, undefined, 'the form stays for another try');
  assert.equal(lpPosts().length, 2, 'new card page');
  assert.equal(dom.nodes['orgdon-iframe'].src, 'https://cardcom/2');
});

test('N132: the charging card page reports a failure: the same popup, no submission', async (t) => {
  const { dom, win, posts, lpPosts, flush, body } = await runForm(t, { charged: true });
  win.onMsg({ origin: 'https://www.example.org.il', source: dom.nodes['orgdon-iframe'].contentWindow, data: { type: 'orgdon-cardcom', status: 'fail' } });
  await flush();
  assert.equal(modalTexts(modalOf(body))[0], 'החיוב לא עבר בהצלחה');
  assert.equal(posts.filter((p) => p.action === 'org_donation_submit').length, 0);
  assert.equal(lpPosts().length, 2);
});
