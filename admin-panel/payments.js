// Payments page: Paynow payments for this person's branches, and refunds. Paynow's API
// cannot send refunds, so a refund is requested here, approved by someone else, sent by hand
// (Paynow dashboard, EcoCash or OneMoney) and then recorded as sent with its reference.
// The server applies every rule again; buttons only show what it says is allowed.
(function () {
  'use strict';

  const { el, api, setUpTopBar, openDialog, errorText, timeEl } = window.Ops;
  const can = (perm) => window.Session.can(perm);

  const root = document.getElementById('opsRoot');
  setUpTopBar();

  const notice = (text) => el('div', { className: 'ops-notice', role: 'alert' }, el('p', {}, text));
  if (!can('payments.view')) {
    root.replaceChildren(notice("You don't have access to this."));
    return;
  }

  const PAYMENT_LABELS = {
    created: 'Started',
    sent: 'Waiting for customer',
    paid: 'Paid',
    failed: 'Failed',
    cancelled: 'Cancelled',
    expired: 'Expired',
    refunded: 'Refunded (any)',
  };
  const PAYMENT_CLASS = { paid: 'pay-st-good', failed: 'pay-st-bad', sent: 'pay-st-wait', created: 'pay-st-wait' };
  const REFUND_LABELS = {
    pending_approval: 'Awaiting approval',
    approved: 'Approved, not sent yet',
    rejected: 'Rejected',
    withdrawn: 'Withdrawn',
    sent: 'Sent',
  };
  const REFUND_CLASS = { pending_approval: 'pay-st-wait', approved: 'pay-st-wait', rejected: 'pay-st-bad', sent: 'pay-st-good' };
  const METHOD_LABELS = { ecocash: 'EcoCash', onemoney: 'OneMoney', card: 'Card (Paynow page)' };
  const VIA_LABELS = { paynow: 'Paynow dashboard', ecocash: 'EcoCash', onemoney: 'OneMoney', bank: 'Bank transfer', cash: 'Cash', other: 'Other' };
  const EVENT_SOURCES = { init: 'Started', poll: 'Status check', callback: 'Paynow update', expiry: 'Expired', job: 'Background check' };

  const money = (n, currency) => (typeof n === 'number' ? `${currency && currency !== 'USD' ? `${currency} ` : '$'}${n.toFixed(2)}` : '');
  const badge = (labels, classes, s) => el('span', { className: `pay-status ${classes[s] || ''}` }, labels[s] || s);
  const shortOrder = (n) => String(n || '').replace(/^order_/, '');
  // Paid orders are numbered after their payment, so only show an order number that differs.
  const orderNote = (orderNumber, reference) => (orderNumber && shortOrder(orderNumber) !== reference ? `Order ${shortOrder(orderNumber)}` : null);

  // --- Layout ---------------------------------------------------------------------
  const tabPayments = el('button', { type: 'button', className: 'pay-tab', id: 'tabPayments', role: 'tab' }, 'Payments');
  const tabRefunds = el('button', { type: 'button', className: 'pay-tab', id: 'tabRefunds', role: 'tab' }, 'Refunds');
  const status = el('p', { className: 'ops-status', role: 'status' });

  const search = el('input', { className: 'ops-input', id: 'searchFilter', type: 'search', placeholder: 'Payment reference, customer number or order number', autocomplete: 'off', spellcheck: 'false' });
  const statusSelect = el('select', { className: 'ops-input', id: 'statusFilter' });
  const methodSelect = el('select', { className: 'ops-input', id: 'methodFilter' });
  const branchSelect = el('select', { className: 'ops-input', id: 'branchFilter' });
  const fromInput = el('input', { className: 'ops-input', id: 'fromFilter', type: 'date' });
  const toInput = el('input', { className: 'ops-input', id: 'toFilter', type: 'date' });
  const branchField = el('div', { className: 'ops-field' }, el('label', { for: 'branchFilter' }, 'Branch'), branchSelect);
  const payBody = el('tbody', {});
  const payPager = el('div', { className: 'ops-pager' });

  const refundStatusSelect = el('select', { className: 'ops-input', id: 'refundStatusFilter' });
  const refundBody = el('tbody', {});
  const refundPager = el('div', { className: 'ops-pager' });

  const th = (text, num) => el('th', { scope: 'col', className: num ? 'ops-num' : '' }, text);

  const paymentsPanel = el(
    'section',
    { className: 'ops-panel', id: 'panelPayments', role: 'tabpanel', 'aria-labelledby': 'tabPayments' },
    el(
      'div',
      { className: 'ops-filters' },
      el('div', { className: 'ops-field pay-search' }, el('label', { for: 'searchFilter' }, 'Search'), search),
      el('div', { className: 'ops-field' }, el('label', { for: 'statusFilter' }, 'Status'), statusSelect),
      el('div', { className: 'ops-field' }, el('label', { for: 'methodFilter' }, 'Method'), methodSelect),
      branchField,
      el('div', { className: 'ops-field pay-date' }, el('label', { for: 'fromFilter' }, 'From'), fromInput),
      el('div', { className: 'ops-field pay-date' }, el('label', { for: 'toFilter' }, 'To'), toInput)
    ),
    el('table', { className: 'ops-table' }, el('thead', {}, el('tr', {}, th('Payment'), th('Status'), th('Method'), th('Amount', true), th('Date'))), payBody),
    payPager
  );

  const refundsPanel = el(
    'section',
    { className: 'ops-panel', id: 'panelRefunds', role: 'tabpanel', 'aria-labelledby': 'tabRefunds' },
    el(
      'div',
      { className: 'pay-manual' },
      el('p', { className: 'pay-manual-title' }, 'Refunds are sent by hand'),
      el(
        'p',
        {},
        'Paynow does not let this system send money back. After a refund is approved, send it from the Paynow dashboard, EcoCash or OneMoney, then record it here with the reference. Only then is it counted as refunded and the customer told in the app.'
      )
    ),
    el('div', { className: 'ops-filters' }, el('div', { className: 'ops-field pay-show' }, el('label', { for: 'refundStatusFilter' }, 'Show'), refundStatusSelect)),
    el('table', { className: 'ops-table' }, el('thead', {}, el('tr', {}, th('Refund'), th('Status'), th('Amount', true), th('Asked by'), th('Asked'))), refundBody),
    refundPager
  );

  root.replaceChildren(
    el(
      'header',
      { className: 'ops-header' },
      el('div', {}, el('h1', {}, 'Payments'), el('p', { className: 'ops-subtitle' }, 'Paynow payments for your branches, and refunds with a second person approving each one.'))
    ),
    status,
    el('div', { className: 'pay-tabs', role: 'tablist', 'aria-label': 'Payments or refunds' }, tabPayments, tabRefunds),
    paymentsPanel,
    refundsPanel
  );

  const fullRow = (body, content) => body.replaceChildren(el('tr', {}, el('td', { colspan: '5', className: 'ops-empty' }, content)));

  const showTab = (which) => {
    const refundsOn = which === 'refunds';
    tabPayments.setAttribute('aria-selected', String(!refundsOn));
    tabRefunds.setAttribute('aria-selected', String(refundsOn));
    paymentsPanel.hidden = refundsOn;
    refundsPanel.hidden = !refundsOn;
    const url = new URL(window.location.href);
    if (refundsOn) url.searchParams.set('tab', 'refunds');
    else url.searchParams.delete('tab');
    window.history.replaceState(null, '', url);
  };
  tabPayments.addEventListener('click', () => showTab('payments'));
  tabRefunds.addEventListener('click', () => showTab('refunds'));

  // --- Payments list -------------------------------------------------------------------
  let page = 1;
  let filled = false;
  let seq = 0;

  const fillFilters = (data) => {
    const chosen = statusSelect.value;
    const total = Payment_total(data.counts);
    statusSelect.replaceChildren(
      new Option(`All (${total})`, ''),
      ...data.statuses.map((s) => new Option(`${PAYMENT_LABELS[s] || s} (${data.counts[s] || 0})`, s))
    );
    statusSelect.value = chosen;
    if (filled) return;
    methodSelect.replaceChildren(new Option('All methods', ''), ...data.methods.map((m) => new Option(METHOD_LABELS[m] || m, m)));
    branchSelect.replaceChildren(new Option('All my branches', ''), ...data.branches.map((b) => new Option(b.name, b.id)));
    branchField.hidden = data.branches.length < 2;
    filled = true;
  };
  // Every status except the "refunded" view, which overlaps with paid.
  const Payment_total = (counts) => Object.entries(counts).filter(([k]) => k !== 'refunded').reduce((n, [, v]) => n + v, 0);

  const paymentQuery = () => {
    const p = new URLSearchParams();
    if (search.value.trim()) p.set('q', search.value.trim());
    if (statusSelect.value) p.set('status', statusSelect.value);
    if (methodSelect.value) p.set('method', methodSelect.value);
    if (branchSelect.value) p.set('branch', branchSelect.value);
    if (fromInput.value) p.set('from', fromInput.value);
    if (toInput.value) p.set('to', toInput.value);
    p.set('page', String(page));
    return p.toString();
  };
  const filtering = () => !!(search.value.trim() || statusSelect.value || methodSelect.value || branchSelect.value || fromInput.value || toInput.value);

  const pagerFor = (holder, data, go) => {
    const pages = Math.max(1, Math.ceil(data.total / data.pageSize));
    const summary = el('p', { className: 'ops-subtitle', 'aria-live': 'polite' }, `${data.total} ${holder === payPager ? 'payment' : 'refund'}${data.total === 1 ? '' : 's'}${pages > 1 ? `, page ${data.page} of ${pages}` : ''}`);
    if (pages < 2) return holder.replaceChildren(summary);
    const prev = el('button', { type: 'button', className: 'ops-btn', disabled: data.page <= 1, on: { click: () => go(-1) } }, 'Previous');
    const next = el('button', { type: 'button', className: 'ops-btn', disabled: data.page >= pages, on: { click: () => go(1) } }, 'Next');
    return holder.replaceChildren(summary, el('div', { className: 'ops-pager-buttons' }, prev, next));
  };

  const paymentRow = (p) =>
    el(
      'tr',
      {},
      el(
        'td',
        { className: 'ops-primary-cell' },
        el('button', { type: 'button', className: 'ops-link pay-ref', on: { click: () => openPayment(p._id) } }, p.reference),
        el('span', { className: 'ops-cell-sub' }, [p.customer, orderNote(p.orderNumber, p.reference), branchField.hidden ? null : p.branchName].filter(Boolean).join(' · ')),
        p.refundOpen ? el('span', { className: 'pay-flag' }, 'Refund in progress') : null,
        p.refunded > 0 ? el('span', { className: 'pay-flag pay-flag-quiet' }, `${money(p.refunded)} refunded`) : null
      ),
      el('td', { 'data-label': 'Status' }, badge(PAYMENT_LABELS, PAYMENT_CLASS, p.status)),
      el('td', { 'data-label': 'Method' }, METHOD_LABELS[p.method] || p.method),
      el('td', { 'data-label': 'Amount', className: 'ops-num' }, money(p.amount, p.currency)),
      el('td', { 'data-label': 'Date' }, timeEl(p.paidAt || p.createdAt))
    );

  const loadPayments = async () => {
    const mine = ++seq;
    try {
      const data = await api.get(`/payments?${paymentQuery()}`);
      if (mine !== seq) return;
      fillFilters(data);
      if (!data.payments.length) fullRow(payBody, el('p', {}, filtering() ? 'No payments match.' : 'No payments in your branches yet.'));
      else payBody.replaceChildren(...data.payments.map(paymentRow));
      pagerFor(payPager, data, (d) => { page += d; loadPayments(); });
    } catch (err) {
      if (mine !== seq) return;
      fullRow(payBody, el('p', { className: 'ops-error' }, errorText(err)));
      payPager.replaceChildren();
    }
  };
  const reloadPayments = () => {
    page = 1;
    loadPayments();
  };

  // --- Refunds list -----------------------------------------------------------------
  let refundPage = 1;
  let refundSeq = 0;
  let sentVia = Object.keys(VIA_LABELS);

  const refundRow = (r) =>
    el(
      'tr',
      {},
      el(
        'td',
        { className: 'ops-primary-cell' },
        el('button', { type: 'button', className: 'ops-link pay-ref', on: { click: () => openPayment(r.paymentId) } }, r.paymentReference),
        el('span', { className: 'ops-cell-sub' }, [r.customer, orderNote(r.orderNumber, r.paymentReference)].filter(Boolean).join(' · ')),
        el('span', { className: 'ops-cell-sub pay-reason' }, r.reason)
      ),
      el('td', { 'data-label': 'Status' }, badge(REFUND_LABELS, REFUND_CLASS, r.status), r.actions.ownRequest && r.status === 'pending_approval' ? el('span', { className: 'ops-cell-sub' }, 'Needs another approver') : null),
      el('td', { 'data-label': 'Amount', className: 'ops-num' }, money(r.amount, r.currency)),
      el('td', { 'data-label': 'Asked by' }, r.requestedBy || ''),
      el('td', { 'data-label': 'Asked' }, timeEl(r.requestedAt))
    );

  const loadRefunds = async () => {
    const mine = ++refundSeq;
    try {
      const chosen = refundStatusSelect.value || 'open';
      const data = await api.get(`/refunds?status=${encodeURIComponent(chosen)}&page=${refundPage}`);
      if (mine !== refundSeq) return;
      sentVia = data.sentVia || sentVia;
      const open = data.counts.pending_approval + data.counts.approved;
      refundStatusSelect.replaceChildren(
        new Option(`Open (${open})`, 'open'),
        ...Object.keys(REFUND_LABELS).map((s) => new Option(`${REFUND_LABELS[s]} (${data.counts[s] || 0})`, s)),
        new Option('All', 'all')
      );
      refundStatusSelect.value = chosen;
      tabRefunds.textContent = open ? `Refunds (${open} open)` : 'Refunds';
      if (!data.refunds.length) fullRow(refundBody, el('p', {}, chosen === 'open' ? 'No refunds waiting.' : 'No refunds here.'));
      else refundBody.replaceChildren(...data.refunds.map(refundRow));
      pagerFor(refundPager, data, (d) => { refundPage += d; loadRefunds(); });
    } catch (err) {
      if (mine !== refundSeq) return;
      fullRow(refundBody, el('p', { className: 'ops-error' }, errorText(err)));
    }
  };

  const refreshAll = (message) => {
    if (message) status.textContent = message;
    loadPayments();
    loadRefunds();
  };

  // --- Payment view ------------------------------------------------------------------
  const facts = (pairs) =>
    el('dl', { className: 'ops-facts' }, ...pairs.filter(([, v]) => v != null && v !== '').flatMap(([k, v]) => [el('dt', {}, k), el('dd', {}, v)]));
  const section = (title, ...children) => el('section', { className: 'pay-section' }, el('h3', { className: 'pay-section-title' }, title), ...children.filter(Boolean));
  let fieldSeq = 0;
  const field = (label, input, hint) => {
    fieldSeq += 1;
    input.id = `f${fieldSeq}`;
    return el('div', { className: 'ops-field' }, el('label', { for: input.id }, label), input, hint ? el('p', { className: 'ops-hint' }, hint) : null);
  };
  const textArea = () => el('textarea', { className: 'ops-input', rows: '3', maxLength: 500 });

  // A small form inside the payment view: fields, an error line and two buttons.
  const inlineForm = ({ title, intro, fields, confirmLabel, danger, onConfirm, onBack }) => {
    const error = el('p', { className: 'ops-error', role: 'alert' });
    const confirm = el('button', { type: 'button', className: `ops-btn ${danger ? 'ops-btn-danger' : 'ops-btn-primary'}` }, confirmLabel);
    const box = el(
      'div',
      { className: 'pay-form' },
      el('p', { className: 'pay-form-title' }, title),
      intro ? el('p', { className: 'ops-hint' }, intro) : null,
      ...fields,
      error,
      el('div', { className: 'pay-form-buttons' }, el('button', { type: 'button', className: 'ops-btn', on: { click: onBack } }, 'Back'), confirm)
    );
    box.addEventListener('input', () => { error.textContent = ''; });
    confirm.addEventListener('click', async () => {
      error.textContent = '';
      confirm.disabled = true;
      try {
        await onConfirm((text) => { error.textContent = text; });
      } catch (err) {
        error.textContent = errorText(err);
      }
      confirm.disabled = false;
    });
    setTimeout(() => { const first = box.querySelector('input, textarea, select'); if (first) first.focus(); }, 0);
    return box;
  };

  const openPayment = async (id) => {
    const { body, foot, close } = openDialog({ title: 'Payment', wide: true });
    foot.append(el('button', { type: 'button', className: 'ops-btn', on: { click: close } }, 'Close'));
    body.replaceChildren(el('p', {}, 'Loading...'));
    let p;
    try {
      p = await api.get(`/payments/${id}`);
    } catch (err) {
      body.replaceChildren(el('p', { className: 'ops-error', role: 'alert' }, errorText(err)));
      return;
    }

    const reload = async (message) => {
      p = await api.get(`/payments/${id}`);
      draw();
      refreshAll(message);
    };

    const refundArea = el('div', { className: 'pay-refund-area' });

    const requestForm = () => {
      const amount = el('input', { className: 'ops-input', type: 'text', inputmode: 'decimal', autocomplete: 'off', value: p.refundable.toFixed(2) });
      const reason = textArea();
      return inlineForm({
        title: 'Ask for a refund',
        intro: `Up to ${money(p.refundable, p.currency)} can be refunded. Another approver has to agree before it is sent.`,
        fields: [field('Amount (USD)', amount, 'Use part of the amount for a single item.'), field('Reason', reason)],
        confirmLabel: 'Send for approval',
        onBack: () => drawRefundArea(),
        onConfirm: async (fail) => {
          if (!/^\d+(\.\d{1,2})?$/.test(amount.value.trim()) || Number(amount.value) <= 0) return fail('Enter the amount in dollars, for example 12.50.');
          if (Number(amount.value) > p.refundable + 1e-9) return fail(`Only ${money(p.refundable)} can be refunded.`);
          if (!reason.value.trim()) return fail('Give a reason.');
          p = await api.post(`/payments/${id}/refunds`, { amount: amount.value.trim(), reason: reason.value.trim() });
          draw();
          refreshAll(`Refund of ${money(Number(amount.value))} sent for approval.`);
        },
      });
    };

    const stepForm = (r, kind) => {
      if (kind === 'sent') {
        const via = el('select', { className: 'ops-input' }, new Option('Choose', ''), ...sentVia.map((v) => new Option(VIA_LABELS[v] || v, v)));
        if (p.method === 'ecocash' || p.method === 'onemoney') via.value = p.method;
        const reference = el('input', { className: 'ops-input', type: 'text', autocomplete: 'off', spellcheck: 'false', maxLength: 100 });
        const note = textArea();
        return inlineForm({
          title: `Record refund of ${money(r.amount, r.currency)} as sent`,
          intro: `Only once the money has actually gone back${p.paidFrom ? ` (the customer paid from ${p.paidFrom})` : ''}. The customer gets a message in the app.`,
          fields: [field('Sent through', via), field('Reference of the refund you sent', reference, 'The transaction ID from Paynow, EcoCash or OneMoney.'), field('Note (optional)', note)],
          confirmLabel: 'Record as sent',
          onBack: () => drawRefundArea(),
          onConfirm: async (fail) => {
            if (!via.value) return fail('Choose how the refund was sent.');
            if (!reference.value.trim()) return fail('Enter the reference of the refund you sent.');
            await api.post(`/refunds/${r._id}/sent`, { via: via.value, reference: reference.value.trim(), note: note.value.trim() });
            await reload(`Refund of ${money(r.amount)} recorded as sent.`);
          },
        });
      }
      const note = textArea();
      const copy = {
        approve: { title: `Approve refund of ${money(r.amount, r.currency)}`, label: 'Note (optional)', button: 'Approve', path: 'approve', done: 'approved. Send it, then record it as sent' },
        reject: { title: `Reject refund of ${money(r.amount, r.currency)}`, label: 'Reason', button: 'Reject', path: 'reject', danger: true, required: true, done: 'rejected' },
        withdraw: { title: `Withdraw refund of ${money(r.amount, r.currency)}`, label: r.status === 'pending_approval' ? 'Note (optional)' : 'Reason', button: 'Withdraw', path: 'withdraw', danger: true, required: r.status !== 'pending_approval', done: 'withdrawn' },
      }[kind];
      return inlineForm({
        title: copy.title,
        intro: kind === 'approve' ? `Asked by ${r.requestedBy}: ${r.reason}` : null,
        fields: [field(copy.label, note)],
        confirmLabel: copy.button,
        danger: copy.danger,
        onBack: () => drawRefundArea(),
        onConfirm: async (fail) => {
          if (copy.required && !note.value.trim()) return fail('Give a reason.');
          await api.post(`/refunds/${r._id}/${copy.path}`, { note: note.value.trim() });
          await reload(`Refund ${copy.done}.`);
        },
      });
    };

    const refundCard = (r) => {
      const a = r.actions;
      const buttons = [
        a.markSent ? el('button', { type: 'button', className: 'ops-btn ops-btn-primary', on: { click: () => refundArea.replaceChildren(stepForm(r, 'sent')) } }, 'Record as sent') : null,
        a.approve ? el('button', { type: 'button', className: 'ops-btn ops-btn-primary', on: { click: () => refundArea.replaceChildren(stepForm(r, 'approve')) } }, 'Approve') : null,
        a.reject ? el('button', { type: 'button', className: 'ops-btn ops-btn-danger', on: { click: () => refundArea.replaceChildren(stepForm(r, 'reject')) } }, 'Reject') : null,
        a.withdraw ? el('button', { type: 'button', className: 'ops-btn', on: { click: () => refundArea.replaceChildren(stepForm(r, 'withdraw')) } }, 'Withdraw') : null,
      ].filter(Boolean);
      const lines = [
        `Asked by ${r.requestedBy || 'someone'}`,
        r.reviewedBy ? `${r.status === 'rejected' ? 'Rejected' : 'Approved'} by ${r.reviewedBy}` : null,
        r.sentBy ? `Recorded as sent by ${r.sentBy}` : null,
      ].filter(Boolean);
      return el(
        'li',
        { className: 'pay-refund' },
        el('div', { className: 'pay-refund-head' }, el('strong', { className: 'ops-num' }, money(r.amount, r.currency)), badge(REFUND_LABELS, REFUND_CLASS, r.status)),
        el('p', { className: 'pay-refund-reason' }, r.reason),
        el('p', { className: 'ops-cell-sub' }, lines.join(' · '), ', ', timeEl(r.sentAt || r.reviewedAt || r.requestedAt)),
        r.reviewNote ? el('p', { className: 'ops-cell-sub' }, `Note: ${r.reviewNote}`) : null,
        r.sentReference ? el('p', { className: 'ops-cell-sub' }, `${VIA_LABELS[r.sentVia] || r.sentVia} reference ${r.sentReference}${r.customerNotified === false ? '. The customer could not be messaged in the app.' : ''}`) : null,
        a.ownRequest && r.status === 'pending_approval' ? el('p', { className: 'ops-hint' }, 'Your request. Another approver has to approve it.') : null,
        r.status === 'approved' && a.markSent ? el('p', { className: 'pay-todo' }, 'Approved. Send the money back by hand, then record it as sent.') : null,
        buttons.length ? el('div', { className: 'pay-refund-buttons' }, ...buttons) : null
      );
    };

    const drawRefundArea = () => {
      const parts = [];
      if (p.canRequestRefund) {
        parts.push(el('button', { type: 'button', className: 'ops-btn', on: { click: () => refundArea.replaceChildren(requestForm()) } }, 'Ask for a refund'));
      }
      if (p.refunds.length) parts.push(el('ul', { className: 'pay-refunds' }, ...p.refunds.map(refundCard)));
      else if (!p.canRequestRefund) parts.push(el('p', { className: 'ops-hint' }, p.status === 'paid' ? 'No refunds.' : 'Only paid payments can be refunded.'));
      refundArea.replaceChildren(...parts);
    };

    const draw = () => {
      const due = p.order && p.order.refundStatus === 'due' && p.refunded === 0;
      body.replaceChildren(
        ...[
          el(
            'div',
            { className: 'pay-head' },
            el('div', {}, el('p', { className: 'pay-number' }, p.reference), el('p', { className: 'ops-cell-sub' }, money(p.amount, p.currency), ' · ', METHOD_LABELS[p.method] || p.method)),
            badge(PAYMENT_LABELS, PAYMENT_CLASS, p.status)
          ),
          due ? el('p', { className: 'pay-alert' }, 'This order was cancelled after payment. A refund is due.') : null,
          section(
            'Refunds',
            p.refunded > 0 ? el('p', { className: 'ops-cell-sub' }, `${money(p.refunded)} refunded so far, ${money(p.refundable)} left.`) : null,
            refundArea
          ),
          section(
            'Details',
            facts([
              ['Customer', p.customer],
              ['Paid from', p.paidFrom],
              ['Order', p.order ? el('a', { className: 'ops-link', href: `orders.html?q=${encodeURIComponent(shortOrder(p.order.orderNumber))}` }, `${shortOrder(p.order.orderNumber)} (${p.order.status})`) : null],
              ['Branch', p.branchName],
              ['Amount', `${money(p.amount, p.currency)} ${p.currency || ''}`.trim()],
              ['Discount', p.discountAmount ? `${p.discountCode ? `${p.discountCode}: ` : ''}-${money(p.discountAmount)}` : null],
              ['Paynow reference', p.paynowReference],
              ['Started', timeEl(p.createdAt)],
              ['Paid', p.paidAt ? timeEl(p.paidAt) : null],
              ['Why it failed', p.failureReason],
            ])
          ),
          section('Items', el('ul', { className: 'pay-items' }, ...p.items.map((i) => el('li', {}, `${i.quantity} x ${i.name}`, el('span', { className: 'ops-num' }, money(i.total)))))),
          section(
            'Paynow history',
            p.events.length
              ? el(
                  'ol',
                  { className: 'pay-events' },
                  ...p.events
                    .slice()
                    .reverse()
                    .map((e) => el('li', {}, el('span', {}, `${EVENT_SOURCES[e.source] || e.source}${e.status ? `: ${e.status}` : ''}`), el('span', { className: 'ops-cell-sub' }, timeEl(e.at), e.note ? ` · ${e.note}` : '')))
                )
              : el('p', { className: 'ops-hint' }, 'No events recorded.')
          ),
        ].filter(Boolean)
      );
      drawRefundArea();
    };
    draw();
  };

  // --- Wiring ------------------------------------------------------------------------
  let searchTimer = null;
  search.addEventListener('input', () => {
    clearTimeout(searchTimer);
    searchTimer = setTimeout(reloadPayments, 300);
  });
  for (const input of [statusSelect, methodSelect, branchSelect, fromInput, toInput]) input.addEventListener('change', reloadPayments);
  refundStatusSelect.addEventListener('change', () => { refundPage = 1; loadRefunds(); });

  const params = new URLSearchParams(window.location.search);
  if (params.get('q')) search.value = params.get('q');
  showTab(params.get('tab') === 'refunds' ? 'refunds' : 'payments');
  fullRow(payBody, el('p', {}, 'Loading...'));
  fullRow(refundBody, el('p', {}, 'Loading...'));
  loadPayments();
  loadRefunds();
  if (params.get('id')) openPayment(params.get('id'));
})();
