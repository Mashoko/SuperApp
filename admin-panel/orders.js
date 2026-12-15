// Orders page: orders for this person's branches, search by order or customer number,
// filters by status, branch and date, and an order view with items, payment, history and
// the next step. The server applies every rule again: which steps are allowed, who can
// move an order back or cancel it, and which branches this person can see.
(function () {
  'use strict';

  const { el, api, setUpTopBar, openDialog, errorText, timeEl } = window.Ops;
  const can = (perm) => window.Session.can(perm);

  const root = document.getElementById('opsRoot');
  setUpTopBar();

  const notice = (text) => el('div', { className: 'ops-notice', role: 'alert' }, el('p', {}, text));
  if (!can('orders.view')) {
    root.replaceChildren(notice("You don't have access to this."));
    return;
  }

  const STATUS_LABELS = {
    pending: 'Awaiting payment',
    confirmed: 'Confirmed',
    processing: 'Processing',
    shipped: 'Shipped',
    delivered: 'Delivered',
    cancelled: 'Cancelled',
  };
  const STATUS_CLASS = {
    pending: 'ord-st-pending',
    confirmed: 'ord-st-confirmed',
    processing: 'ord-st-processing',
    shipped: 'ord-st-shipped',
    delivered: 'ord-st-delivered',
    cancelled: 'ord-st-cancelled',
  };
  const NEXT_LABELS = {
    confirmed: 'Confirm order',
    processing: 'Start processing',
    shipped: 'Mark as shipped',
    delivered: 'Mark as delivered',
  };
  const PAYMENT_LABELS = { paid: 'Paid', pending: 'Not paid' };
  const REFUND_LABELS = { due: 'Due', partly_refunded: 'Partly refunded', refunded: 'Refunded' };
  const METHOD_LABELS = { ecocash: 'EcoCash', onemoney: 'OneMoney', card: 'Card', web: 'Paynow web' };

  const money = (n) => (typeof n === 'number' ? `$${n.toFixed(2)}` : '');
  const statusBadge = (s) => el('span', { className: `ord-status ${STATUS_CLASS[s] || ''}` }, STATUS_LABELS[s] || s);
  const shortId = (orderId) => String(orderId || '').replace(/^order_/, '');

  // --- Layout -------------------------------------------------------------------
  const statusSelect = el('select', { className: 'ops-input', id: 'statusFilter' });
  const branchSelect = el('select', { className: 'ops-input', id: 'branchFilter' });
  const fromInput = el('input', { className: 'ops-input', id: 'fromFilter', type: 'date' });
  const toInput = el('input', { className: 'ops-input', id: 'toFilter', type: 'date' });
  const search = el('input', {
    className: 'ops-input',
    id: 'searchFilter',
    type: 'search',
    placeholder: 'Order number or customer number',
    autocomplete: 'off',
    spellcheck: 'false',
  });
  const branchField = el('div', { className: 'ops-field' }, el('label', { for: 'branchFilter' }, 'Branch'), branchSelect);
  const tbody = el('tbody', {});
  const pager = el('div', { className: 'ops-pager' });
  const status = el('p', { className: 'ops-status', role: 'status' });

  root.replaceChildren(
    el(
      'header',
      { className: 'ops-header' },
      el('div', {}, el('h1', {}, 'Orders'), el('p', { className: 'ops-subtitle' }, 'Orders for your branches. Move each one forward a step at a time; every change is recorded.'))
    ),
    status,
    el(
      'section',
      { className: 'ops-panel', 'aria-label': 'Orders' },
      el(
        'div',
        { className: 'ops-filters' },
        el('div', { className: 'ops-field ord-search' }, el('label', { for: 'searchFilter' }, 'Search'), search),
        el('div', { className: 'ops-field' }, el('label', { for: 'statusFilter' }, 'Status'), statusSelect),
        branchField,
        el('div', { className: 'ops-field ord-date' }, el('label', { for: 'fromFilter' }, 'Placed from'), fromInput),
        el('div', { className: 'ops-field ord-date' }, el('label', { for: 'toFilter' }, 'Placed to'), toInput)
      ),
      el(
        'table',
        { className: 'ops-table' },
        el(
          'thead',
          {},
          el(
            'tr',
            {},
            el('th', { scope: 'col' }, 'Order'),
            el('th', { scope: 'col' }, 'Status'),
            el('th', { scope: 'col' }, 'Payment'),
            el('th', { scope: 'col', className: 'ops-num' }, 'Total'),
            el('th', { scope: 'col' }, 'Placed')
          )
        ),
        tbody
      ),
      pager
    )
  );

  const fullRow = (content) => el('tr', {}, el('td', { colspan: '5', className: 'ops-empty' }, content));

  // --- List -----------------------------------------------------------------------
  let page = 1;
  let filtersFilled = false;
  let requestSeq = 0;

  const fillFilters = (data) => {
    const chosen = statusSelect.value;
    const total = Object.values(data.counts).reduce((a, b) => a + b, 0);
    statusSelect.replaceChildren(
      new Option(`All (${total})`, ''),
      ...data.statuses.map((s) => new Option(`${STATUS_LABELS[s] || s} (${data.counts[s] || 0})`, s))
    );
    statusSelect.value = chosen;
    if (!filtersFilled) {
      branchSelect.replaceChildren(new Option('All my branches', ''), ...data.branches.map((b) => new Option(b.name, b.id)));
      branchField.hidden = data.branches.length < 2;
      filtersFilled = true;
    }
  };

  const query = () => {
    const params = new URLSearchParams();
    if (search.value.trim()) params.set('q', search.value.trim());
    if (statusSelect.value) params.set('status', statusSelect.value);
    if (branchSelect.value) params.set('branch', branchSelect.value);
    if (fromInput.value) params.set('from', fromInput.value);
    if (toInput.value) params.set('to', toInput.value);
    params.set('page', String(page));
    return params.toString();
  };

  const filtering = () => !!(search.value.trim() || statusSelect.value || branchSelect.value || fromInput.value || toInput.value);

  const row = (o) =>
    el(
      'tr',
      {},
      el(
        'td',
        { className: 'ops-primary-cell' },
        el('button', { type: 'button', className: 'ops-link ord-id', on: { click: () => openOrder(o._id) } }, shortId(o.orderId)),
        el(
          'span',
          { className: 'ops-cell-sub' },
          [o.customer, `${o.itemCount} item${o.itemCount === 1 ? '' : 's'}`, branchField.hidden ? null : o.branchName].filter(Boolean).join(' · ')
        ),
        o.hasShortages ? el('span', { className: 'ord-flag' }, 'Stock short') : null,
        o.refundStatus === 'due' ? el('span', { className: 'ord-flag' }, 'Refund due') : null,
        o.refundStatus === 'partly_refunded' || o.refundStatus === 'refunded' ? el('span', { className: 'ord-flag ord-flag-quiet' }, REFUND_LABELS[o.refundStatus]) : null
      ),
      el('td', { 'data-label': 'Status' }, statusBadge(o.status)),
      el('td', { 'data-label': 'Payment' }, PAYMENT_LABELS[o.paymentStatus] || o.paymentStatus || ''),
      el('td', { 'data-label': 'Total', className: 'ops-num' }, money(o.total)),
      el('td', { 'data-label': 'Placed' }, timeEl(o.createdAt))
    );

  const load = async () => {
    const mine = ++requestSeq;
    try {
      const data = await api.get(`/orders?${query()}`);
      if (mine !== requestSeq) return;
      fillFilters(data);
      if (!data.orders.length) {
        tbody.replaceChildren(fullRow(el('p', {}, filtering() ? 'No orders match.' : 'No orders in your branches yet.')));
      } else {
        tbody.replaceChildren(...data.orders.map(row));
      }
      const pages = Math.max(1, Math.ceil(data.total / data.pageSize));
      const summary = el('p', { className: 'ops-subtitle', 'aria-live': 'polite' }, `${data.total} order${data.total === 1 ? '' : 's'}${pages > 1 ? `, page ${data.page} of ${pages}` : ''}`);
      if (pages > 1) {
        const prev = el('button', { type: 'button', className: 'ops-btn', disabled: data.page <= 1, on: { click: () => { page -= 1; load(); } } }, 'Previous');
        const next = el('button', { type: 'button', className: 'ops-btn', disabled: data.page >= pages, on: { click: () => { page += 1; load(); } } }, 'Next');
        pager.replaceChildren(summary, el('div', { className: 'ops-pager-buttons' }, prev, next));
      } else {
        pager.replaceChildren(summary);
      }
    } catch (err) {
      if (mine !== requestSeq) return;
      tbody.replaceChildren(fullRow(el('p', { className: 'ops-error' }, errorText(err))));
      pager.replaceChildren();
    }
  };

  const reload = () => {
    page = 1;
    load();
  };

  // --- Order view ---------------------------------------------------------------------
  const facts = (pairs) =>
    el('dl', { className: 'ops-facts' }, ...pairs.filter(([, v]) => v != null && v !== '').flatMap(([k, v]) => [el('dt', {}, k), el('dd', {}, v)]));

  const section = (title, ...children) => el('section', { className: 'ord-section' }, el('h3', { className: 'ord-section-title' }, title), ...children);

  const itemsTable = (o) =>
    el(
      'table',
      { className: 'ops-table ord-items' },
      el(
        'thead',
        {},
        el(
          'tr',
          {},
          el('th', { scope: 'col' }, 'Product'),
          el('th', { scope: 'col', className: 'ops-num' }, 'Qty'),
          el('th', { scope: 'col', className: 'ops-num' }, 'Price'),
          el('th', { scope: 'col', className: 'ops-num' }, 'Total')
        )
      ),
      el(
        'tbody',
        {},
        ...o.items.map((i) =>
          el(
            'tr',
            {},
            el('td', { className: 'ops-primary-cell' }, i.name),
            el('td', { 'data-label': 'Qty', className: 'ops-num' }, `${i.quantity}${i.unit && i.unit !== 'each' ? ` ${i.unit}` : ''}`),
            el('td', { 'data-label': 'Price', className: 'ops-num' }, money(i.price)),
            el('td', { 'data-label': 'Total', className: 'ops-num' }, money(i.total))
          )
        )
      )
    );

  const historyList = (o) => {
    if (!o.history.length) return el('p', { className: 'ops-hint' }, 'No changes yet.');
    return el(
      'ol',
      { className: 'ord-history' },
      ...o.history
        .slice()
        .reverse()
        .map((h) =>
          el(
            'li',
            {},
            el('span', { className: 'ord-history-what' }, `${STATUS_LABELS[h.from] || h.from} to ${STATUS_LABELS[h.to] || h.to}`),
            el('span', { className: 'ops-cell-sub' }, timeEl(h.at), h.by ? ` by ${h.by}` : ''),
            h.note ? el('span', { className: 'ord-history-note' }, h.note) : null
          )
        )
    );
  };

  // A reason box shown inside the order view for moving back or cancelling.
  const reasonStep = ({ title, hint, confirmLabel, danger, onConfirm, onBack }) => {
    const id = `reason${Date.now()}`;
    const reason = el('textarea', { className: 'ops-input', id, rows: '3', maxLength: 500 });
    const error = el('p', { className: 'ops-error', role: 'alert' });
    reason.addEventListener('input', () => { error.textContent = ''; });
    const confirm = el('button', { type: 'button', className: `ops-btn ${danger ? 'ops-btn-danger' : 'ops-btn-primary'}` }, confirmLabel);
    confirm.addEventListener('click', async () => {
      if (!reason.value.trim()) {
        error.textContent = 'Give a reason.';
        reason.focus();
        return;
      }
      confirm.disabled = true;
      try {
        await onConfirm(reason.value.trim());
      } catch (err) {
        error.textContent = errorText(err);
        confirm.disabled = false;
      }
    });
    const box = el(
      'div',
      { className: 'ord-reason' },
      el('p', { className: 'ord-reason-title' }, title),
      hint ? el('p', { className: 'ops-hint' }, hint) : null,
      el('div', { className: 'ops-field' }, el('label', { for: id }, 'Reason'), reason),
      error,
      el('div', { className: 'ord-reason-buttons' }, el('button', { type: 'button', className: 'ops-btn', on: { click: onBack } }, 'Keep as is'), confirm)
    );
    setTimeout(() => reason.focus(), 0);
    return box;
  };

  const openOrder = async (id) => {
    const { body, foot, close } = openDialog({ title: 'Order', wide: true });
    body.replaceChildren(el('p', {}, 'Loading...'));
    foot.append(el('button', { type: 'button', className: 'ops-btn', on: { click: close } }, 'Close'));
    let order;
    try {
      order = await api.get(`/orders/${id}`);
    } catch (err) {
      body.replaceChildren(el('p', { className: 'ops-error', role: 'alert' }, errorText(err)));
      return;
    }

    const changed = (updated, message) => {
      order = updated;
      status.textContent = message;
      draw();
      load();
    };

    const actionsBar = () => {
      const a = order.actions;
      const bar = el('div', { className: 'ord-actions' });
      const error = el('p', { className: 'ops-error', role: 'alert' });
      if (a.next) {
        const next = el('button', { type: 'button', className: 'ops-btn ops-btn-primary' }, NEXT_LABELS[a.next] || a.next);
        next.addEventListener('click', async () => {
          next.disabled = true;
          error.textContent = '';
          try {
            const updated = await api.post(`/orders/${order._id}/status`, { to: a.next });
            changed(updated, `Order ${shortId(order.orderId)} is now ${STATUS_LABELS[updated.status].toLowerCase()}.`);
          } catch (err) {
            error.textContent = errorText(err);
            next.disabled = false;
          }
        });
        bar.append(next);
      }
      if (a.back) {
        bar.append(
          el(
            'button',
            {
              type: 'button',
              className: 'ops-btn',
              on: {
                click: () =>
                  actionArea.replaceChildren(
                    reasonStep({
                      title: `Move back to ${STATUS_LABELS[a.back].toLowerCase()}`,
                      hint: 'Only for a step marked by mistake, or a parcel that came back.',
                      confirmLabel: 'Move back',
                      onBack: () => actionArea.replaceChildren(actionsBar()),
                      onConfirm: async (reason) => {
                        const updated = await api.post(`/orders/${order._id}/status`, { to: a.back, note: reason });
                        changed(updated, `Order ${shortId(order.orderId)} moved back to ${STATUS_LABELS[updated.status].toLowerCase()}.`);
                      },
                    })
                  ),
              },
            },
            `Move back to ${STATUS_LABELS[a.back].toLowerCase()}`
          )
        );
      }
      if (a.cancel) {
        const paid = order.paymentStatus === 'paid';
        bar.append(
          el(
            'button',
            {
              type: 'button',
              className: 'ops-btn ops-btn-danger ord-cancel',
              on: {
                click: () =>
                  actionArea.replaceChildren(
                    reasonStep({
                      title: 'Cancel this order',
                      hint: paid
                        ? 'The items go back into stock and the order is marked refund due. The refund itself is not sent from here.'
                        : 'The order has not been paid, so no refund is needed.',
                      confirmLabel: 'Cancel order',
                      danger: true,
                      onBack: () => actionArea.replaceChildren(actionsBar()),
                      onConfirm: async (reason) => {
                        const updated = await api.post(`/orders/${order._id}/cancel`, { reason });
                        changed(updated, `Order ${shortId(order.orderId)} cancelled.${updated.refundStatus === 'due' ? ' Refund due.' : ''}`);
                      },
                    })
                  ),
              },
            },
            'Cancel order'
          )
        );
      }
      if (!bar.childNodes.length) {
        const why =
          order.status === 'delivered' || order.status === 'cancelled'
            ? 'Nothing more to do on this order.'
            : order.status === 'pending' && order.paymentStatus !== 'paid'
              ? 'Waiting for the customer to pay.'
              : 'You cannot change this order.';
        return el('p', { className: 'ops-hint' }, why);
      }
      return el('div', {}, bar, error);
    };

    const actionArea = el('div', { className: 'ord-action-area' });

    const draw = () => {
      const o = order;
      actionArea.replaceChildren(actionsBar());
      const alerts = [];
      if (o.refundStatus === 'due') {
        alerts.push(
          el(
            'p',
            { className: 'ord-alert' },
            'Refund due: this paid order was cancelled. ',
            o.payment && o.payment.id && can('payments.view')
              ? el('a', { className: 'ops-link', href: `payments.html?id=${encodeURIComponent(o.payment.id)}` }, 'Open the payment to refund it')
              : 'Ask someone with payment access to refund it.'
          )
        );
      }
      if (o.shortages.length) {
        alerts.push(el('p', { className: 'ord-alert' }, `Paid after the stock ran out: ${o.shortages.reduce((n, s) => n + s.quantity, 0)} item(s) were not in stock. Restock or refund before shipping.`));
      }
      const parts = [
        el(
          'div',
          { className: 'ord-head' },
          el('div', {}, el('p', { className: 'ord-number' }, shortId(o.orderId)), el('p', { className: 'ops-cell-sub' }, 'Placed ', timeEl(o.createdAt))),
          statusBadge(o.status)
        ),
        ...alerts,
        actionArea,
        section('Items', itemsTable(o), facts([
          ['Discount', o.discountAmount ? `${o.discountCode ? `${o.discountCode}: ` : ''}-${money(o.discountAmount)}` : null],
          ['Total', el('strong', { className: 'ops-num' }, money(o.total))],
        ])),
        el(
          'div',
          { className: 'ord-columns' },
          section('Delivery', facts([
            ['Customer', o.customer],
            ['Address', o.shippingAddress || el('span', { className: 'ops-cell-sub' }, 'No address given')],
            ['Branch', o.branchName],
          ])),
          section('Payment', facts([
            ['Status', PAYMENT_LABELS[o.paymentStatus] || o.paymentStatus],
            ['Method', o.payment ? METHOD_LABELS[o.payment.method] || o.payment.method : null],
            ['Reference', o.payment ? (can('payments.view') ? el('a', { className: 'ops-link', href: `payments.html?id=${encodeURIComponent(o.payment.id)}` }, o.payment.reference) : o.payment.reference) : null],
            ['Paid', o.payment && o.payment.paidAt ? timeEl(o.payment.paidAt) : null],
            ['Refund', o.refundStatus ? REFUND_LABELS[o.refundStatus] || o.refundStatus : null],
          ]))
        ),
        o.cancelReason ? section('Cancelled', facts([['Reason', o.cancelReason], ['Stock', o.stockReturned ? 'Returned to stock' : 'Nothing to return']])) : null,
        section('History', historyList(o)),
      ];
      body.replaceChildren(...parts.filter(Boolean));
    };
    draw();
  };

  // --- Filters ------------------------------------------------------------------------
  let searchTimer = null;
  search.addEventListener('input', () => {
    clearTimeout(searchTimer);
    searchTimer = setTimeout(reload, 300);
  });
  for (const input of [statusSelect, branchSelect, fromInput, toInput]) input.addEventListener('change', reload);

  const startQuery = new URLSearchParams(window.location.search).get('q');
  if (startQuery) search.value = startQuery;
  tbody.replaceChildren(fullRow(el('p', {}, 'Loading...')));
  load();
})();
