// Inventory page: stock per product for this person's branches, adjustments with a reason,
// moving stock between branches, low-stock levels and the stock history. The server
// limits everyone to their own branches and checks every permission again.
(function () {
  'use strict';

  const { el, api, setUpTopBar, openDialog, errorText, timeEl } = window.Ops;
  const can = (perm) => window.Session.can(perm);

  const root = document.getElementById('opsRoot');
  setUpTopBar();

  const notice = (text) => el('div', { className: 'ops-notice', role: 'alert' }, el('p', {}, text));
  if (!can('inventory.view')) {
    root.replaceChildren(notice("You don't have access to this."));
    return;
  }
  const canAdjust = can('inventory.adjust');
  const canHistory = can('inventory.history.view');

  const TYPE_LABELS = {
    opening: 'Opening stock',
    received: 'Received',
    returned: 'Returned',
    damaged: 'Damaged',
    removed: 'Removed',
    correction: 'Count correction',
    transfer_out: 'Moved out',
    transfer_in: 'Moved in',
    sale: 'Sale (checkout)',
    sale_released: 'Sale cancelled',
    order_cancelled: 'Order cancelled',
  };
  const signed = (n) => (n > 0 ? `+${n}` : String(n));
  const unitText = (p) => (p.unit && p.unit !== 'each' ? ` ${p.unit}` : '');

  // --- Layout -------------------------------------------------------------------
  const levelSelect = el('select', { className: 'ops-input', id: 'levelFilter' });
  const branchSelect = el('select', { className: 'ops-input', id: 'branchFilter' });
  const search = el('input', { className: 'ops-input', id: 'searchFilter', type: 'search', placeholder: 'Product name', autocomplete: 'off' });
  const branchField = el('div', { className: 'ops-field' }, el('label', { for: 'branchFilter' }, 'Branch'), branchSelect);
  const tbody = el('tbody', {});
  const summary = el('p', { className: 'ops-subtitle', 'aria-live': 'polite' });
  const status = el('p', { className: 'ops-status', role: 'status' });

  const historyBody = el('tbody', {});
  const historyPager = el('div', { className: 'ops-pager' });

  root.replaceChildren(
    el(
      'header',
      { className: 'ops-header' },
      el('div', {}, el('h1', {}, 'Inventory'), el('p', { className: 'ops-subtitle' }, 'Stock for your branches. Every change needs a reason and is kept in the stock history.'))
    ),
    status,
    el(
      'section',
      { className: 'ops-panel', 'aria-label': 'Stock' },
      el(
        'div',
        { className: 'ops-filters' },
        el('div', { className: 'ops-field' }, el('label', { for: 'levelFilter' }, 'Show'), levelSelect),
        branchField,
        el('div', { className: 'ops-field ops-field-grow' }, el('label', { for: 'searchFilter' }, 'Search'), search)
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
            el('th', { scope: 'col' }, 'Product'),
            el('th', { scope: 'col', className: 'ops-num' }, 'In stock'),
            el('th', { scope: 'col', className: 'ops-num' }, 'Alert at'),
            el('th', { scope: 'col' }, 'Level'),
            el('th', { scope: 'col' }, el('span', { className: 'ops-sr-only' }, 'Actions'))
          )
        ),
        tbody
      ),
      el('div', { className: 'ops-pager' }, summary)
    ),
    canHistory
      ? el(
          'section',
          { className: 'ops-panel inv-history', 'aria-labelledby': 'historyTitle' },
          el('h2', { id: 'historyTitle', className: 'inv-section-title' }, 'Recent stock changes'),
          el(
            'table',
            { className: 'ops-table' },
            el(
              'thead',
              {},
              el(
                'tr',
                {},
                el('th', { scope: 'col' }, 'When'),
                el('th', { scope: 'col' }, 'Product'),
                el('th', { scope: 'col' }, 'What happened'),
                el('th', { scope: 'col', className: 'ops-num' }, 'Change'),
                el('th', { scope: 'col', className: 'ops-num' }, 'Stock after'),
                el('th', { scope: 'col' }, 'By')
              )
            ),
            historyBody
          ),
          historyPager
        )
      : null
  );

  const fullRow = (cols, content) => el('tr', {}, el('td', { colspan: String(cols), className: 'ops-empty' }, content));

  // --- Stock list -----------------------------------------------------------------
  let data = { products: [], counts: { total: 0, low: 0, out: 0 }, branches: [], adjustments: [] };

  const levelBadge = (p) => {
    if (p.stock === 0) return el('span', { className: 'ops-badge ops-badge-disabled' }, 'Out of stock');
    if (p.low) return el('span', { className: 'ops-badge ops-badge-pending' }, 'Low');
    return el('span', { className: 'ops-badge ops-badge-active' }, 'OK');
  };

  const fillFilters = () => {
    const level = levelSelect.value;
    levelSelect.replaceChildren(
      new Option(`All products (${data.counts.total})`, ''),
      new Option(`Low stock (${data.counts.low})`, 'low'),
      new Option(`Out of stock (${data.counts.out})`, 'out')
    );
    levelSelect.value = level;
    const branch = branchSelect.value;
    branchSelect.replaceChildren(new Option('All my branches', ''), ...data.branches.map((b) => new Option(b.name, b.id)));
    branchSelect.value = branch;
    branchField.hidden = data.branches.length < 2;
  };

  const render = () => {
    const q = search.value.trim().toLowerCase();
    const level = levelSelect.value;
    const branch = branchSelect.value;
    const rows = data.products.filter(
      (p) =>
        (!q || p.name.toLowerCase().includes(q)) &&
        (!branch || p.branchId === branch) &&
        (!level || (level === 'low' ? p.low : p.stock === 0))
    );
    if (!data.products.length) {
      tbody.replaceChildren(fullRow(5, el('p', {}, 'No products in your branches yet.')));
    } else if (!rows.length) {
      tbody.replaceChildren(fullRow(5, el('p', {}, 'No products match.')));
    } else {
      tbody.replaceChildren(
        ...rows.map((p) =>
          el(
            'tr',
            {},
            el(
              'td',
              { className: 'ops-primary-cell' },
              canHistory ? el('button', { type: 'button', className: 'ops-link', on: { click: () => openDetail(p) } }, p.name) : el('span', {}, p.name),
              el('span', { className: 'ops-cell-sub' }, [p.branchName, p.status !== 'published' ? 'Not live yet' : null].filter(Boolean).join(' · '))
            ),
            el('td', { 'data-label': 'In stock', className: 'ops-num' }, `${p.stock}${unitText(p)}`),
            el('td', { 'data-label': 'Alert at', className: 'ops-num' }, p.lowStockAt == null ? el('span', { className: 'ops-cell-sub' }, 'Not set') : String(p.lowStockAt)),
            el('td', { 'data-label': 'Level' }, levelBadge(p)),
            el(
              'td',
              {},
              el(
                'div',
                { className: 'inv-actions' },
                canAdjust ? el('button', { type: 'button', className: 'ops-btn', on: { click: () => openAdjust(p) } }, 'Adjust stock') : null,
                canAdjust && data.branches.length > 1 ? el('button', { type: 'button', className: 'ops-btn', on: { click: () => openMove(p) } }, 'Move') : null
              )
            )
          )
        )
      );
    }
    summary.textContent = rows.length === data.products.length ? `${rows.length} product${rows.length === 1 ? '' : 's'}` : `Showing ${rows.length} of ${data.products.length}`;
  };

  const load = async () => {
    try {
      data = await api.get('/inventory');
      fillFilters();
      render();
    } catch (err) {
      tbody.replaceChildren(fullRow(5, el('p', { className: 'ops-error' }, errorText(err))));
    }
  };

  // --- History --------------------------------------------------------------------
  let historyPage = 1;
  const historyRow = (m, withProduct) =>
    el(
      'tr',
      {},
      el('td', { 'data-label': 'When' }, timeEl(m.at)),
      withProduct ? el('td', { 'data-label': 'Product' }, m.productName || 'Deleted product') : null,
      el(
        'td',
        { 'data-label': 'What happened' },
        TYPE_LABELS[m.type] || m.type,
        m.reason ? el('span', { className: 'ops-cell-sub' }, m.reason) : null,
        m.reference ? el('span', { className: 'ops-cell-sub' }, m.reference) : null
      ),
      el('td', { 'data-label': 'Change', className: `ops-num ${m.change < 0 ? 'inv-down' : 'inv-up'}` }, signed(m.change)),
      el('td', { 'data-label': 'Stock after', className: 'ops-num' }, String(m.quantityAfter)),
      el('td', { 'data-label': 'By' }, m.actorName || el('span', { className: 'ops-cell-sub' }, 'Automatic'))
    );

  const loadHistory = async () => {
    if (!canHistory) return;
    try {
      const h = await api.get(`/inventory/history?page=${historyPage}&limit=20`);
      historyBody.replaceChildren(...(h.items.length ? h.items.map((m) => historyRow(m, true)) : [fullRow(6, el('p', {}, 'No stock changes yet.'))]));
      const prev = el('button', { type: 'button', className: 'ops-btn', disabled: h.page <= 1, on: { click: () => { historyPage -= 1; loadHistory(); } } }, 'Previous');
      const next = el('button', { type: 'button', className: 'ops-btn', disabled: h.page >= h.totalPages, on: { click: () => { historyPage += 1; loadHistory(); } } }, 'Next');
      historyPager.replaceChildren(el('p', { className: 'ops-subtitle' }, `Page ${h.page} of ${h.totalPages}`), el('div', { className: 'ops-pager-buttons' }, prev, next));
    } catch (err) {
      historyBody.replaceChildren(fullRow(6, el('p', { className: 'ops-error' }, errorText(err))));
    }
  };

  const refresh = (message) => {
    status.textContent = message || '';
    load();
    loadHistory();
  };

  // --- Dialog helpers -------------------------------------------------------------
  const field = (id, label, input, hint) =>
    el('div', { className: 'ops-field' }, el('label', { for: id }, label), input, hint ? el('p', { className: 'ops-hint', id: `${id}Hint` }, hint) : null);
  const numberInput = (id) => el('input', { className: 'ops-input', id, type: 'number', min: '0', inputmode: 'numeric', autocomplete: 'off' });
  const reasonInput = (id) => el('textarea', { className: 'ops-input', id, rows: '3', maxLength: 500 });

  // --- Adjust -----------------------------------------------------------------------
  const openAdjust = (p) => {
    const { body, foot, close } = openDialog({ title: `Adjust stock: ${p.name}` });
    const options = data.adjustments.map((a, i) =>
      el(
        'label',
        { className: 'ops-role-option' },
        el('input', { type: 'radio', name: 'adjustType', value: a.key, checked: i === 0 }),
        el('span', { className: 'ops-role-name' }, a.label)
      )
    );
    const quantity = numberInput('adjustQty');
    const quantityLabel = el('label', { for: 'adjustQty' }, 'How many');
    const preview = el('p', { className: 'ops-hint', 'aria-live': 'polite' });
    const reason = reasonInput('adjustReason');
    const error = el('p', { className: 'ops-error', role: 'alert' });

    const chosen = () => data.adjustments.find((a) => a.key === body.querySelector('input[name="adjustType"]:checked').value);
    const update = () => {
      const a = chosen();
      quantityLabel.textContent = a.sign === 0 ? 'Counted quantity' : 'How many';
      const n = Number(quantity.value);
      if (quantity.value === '' || !Number.isInteger(n) || n < 0) {
        preview.textContent = `In stock now: ${p.stock}`;
        return;
      }
      const after = a.sign === 0 ? n : p.stock + a.sign * n;
      preview.textContent = after < 0 ? `Only ${p.stock} in stock.` : `Stock goes from ${p.stock} to ${after}.`;
    };
    body.addEventListener('change', update);
    quantity.addEventListener('input', update);
    body.addEventListener('input', () => { error.textContent = ''; });

    body.append(
      el('fieldset', { className: 'ops-role-list' }, el('legend', { className: 'ops-label' }, 'What happened'), ...options),
      el('div', { className: 'ops-field' }, quantityLabel, quantity, preview),
      field('adjustReason', 'Reason', reason, 'For example the supplier, the invoice number or what was damaged.'),
      error
    );
    update();
    const save = el('button', { type: 'button', className: 'ops-btn ops-btn-primary' }, 'Save');
    save.addEventListener('click', async () => {
      error.textContent = '';
      const n = Number(quantity.value);
      if (quantity.value === '' || !Number.isInteger(n) || n < 0) {
        error.textContent = 'Enter a whole number.';
        quantity.focus();
        return;
      }
      if (!reason.value.trim()) {
        error.textContent = 'Give a reason for this change.';
        reason.focus();
        return;
      }
      save.disabled = true;
      try {
        const res = await api.post(`/inventory/${p._id}/adjust`, { type: chosen().key, quantity: n, reason: reason.value.trim() });
        close();
        refresh(`${p.name}: stock is now ${res.product.stock}.`);
      } catch (err) {
        error.textContent = errorText(err);
        save.disabled = false;
      }
    });
    foot.append(el('button', { type: 'button', className: 'ops-btn', on: { click: close } }, 'Cancel'), save);
    quantity.focus();
  };

  // --- Move between branches -----------------------------------------------------------
  const openMove = (p) => {
    const { body, foot, close } = openDialog({ title: `Move stock: ${p.name}` });
    // Each other branch: the same product if it is listed there, otherwise a new copy.
    const sameName = (x) => x.name.trim().toLowerCase() === p.name.trim().toLowerCase();
    const destination = el('select', { className: 'ops-input', id: 'moveTo' }, new Option('Choose a branch', ''));
    for (const b of data.branches.filter((x) => x.id !== p.branchId)) {
      const matches = data.products.filter((x) => x.branchId === b.id && sameName(x));
      for (const m of matches) destination.appendChild(new Option(`${b.name}: ${m.name} (${m.stock} in stock)`, `product:${m._id}`));
      if (!matches.length) {
        const option = new Option(`${b.name}: add this product there${b.isActive ? '' : ' (branch inactive)'}`, `branch:${b.id}`);
        option.disabled = !b.isActive;
        destination.appendChild(option);
      }
    }
    const quantity = numberInput('moveQty');
    quantity.min = '1';
    quantity.max = String(p.stock);
    const reason = reasonInput('moveReason');
    const error = el('p', { className: 'ops-error', role: 'alert' });
    body.append(
      el('p', { className: 'ops-hint' }, `${p.branchName}: ${p.stock} in stock.`),
      field('moveTo', 'Move to', destination, 'If the product is not listed at that branch yet, a copy is added there with the same details.'),
      field('moveQty', 'How many', quantity),
      field('moveReason', 'Reason', reason),
      error
    );
    body.addEventListener('input', () => { error.textContent = ''; });
    body.addEventListener('change', () => { error.textContent = ''; });
    const save = el('button', { type: 'button', className: 'ops-btn ops-btn-primary' }, 'Move stock');
    save.addEventListener('click', async () => {
      error.textContent = '';
      const n = Number(quantity.value);
      if (!destination.value) {
        error.textContent = 'Choose where the stock goes.';
        destination.focus();
        return;
      }
      if (!Number.isInteger(n) || n < 1) {
        error.textContent = 'Enter a whole number above 0.';
        quantity.focus();
        return;
      }
      if (n > p.stock) {
        error.textContent = `Only ${p.stock} in stock.`;
        quantity.focus();
        return;
      }
      if (!reason.value.trim()) {
        error.textContent = 'Give a reason for this move.';
        reason.focus();
        return;
      }
      const [kind, id] = destination.value.split(':');
      save.disabled = true;
      try {
        const res = await api.post(`/inventory/${p._id}/transfer`, {
          quantity: n,
          reason: reason.value.trim(),
          ...(kind === 'product' ? { toProductId: id } : { toBranchId: id }),
        });
        close();
        const copyNote = res.to.created ? ` It was added to ${res.to.branchName}${res.to.status === 'published' ? '' : ' as a draft, which needs publishing before customers see it'}.` : '';
        refresh(`Moved ${n} of ${p.name} to ${res.to.branchName}.${copyNote}`);
      } catch (err) {
        error.textContent = errorText(err);
        save.disabled = false;
      }
    });
    foot.append(el('button', { type: 'button', className: 'ops-btn', on: { click: close } }, 'Cancel'), save);
    destination.focus();
  };

  // --- Product detail: history and low-stock level -------------------------------------
  const openDetail = (p) => {
    const { body, foot, close } = openDialog({ title: p.name, wide: true });
    const historyTable = el('tbody', {}, fullRow(5, el('p', {}, 'Loading...')));
    if (canAdjust) {
      const level = numberInput('lowStockAt');
      level.value = p.lowStockAt == null ? '' : String(p.lowStockAt);
      const levelError = el('p', { className: 'ops-error', role: 'alert' });
      const saveLevel = el('button', { type: 'button', className: 'ops-btn' }, 'Save alert level');
      saveLevel.addEventListener('click', async () => {
        levelError.textContent = '';
        const raw = level.value.trim();
        if (raw !== '' && !(Number.isInteger(Number(raw)) && Number(raw) >= 0)) {
          levelError.textContent = 'Enter a whole number, or leave it empty for no alert.';
          return;
        }
        saveLevel.disabled = true;
        try {
          await api.patch(`/inventory/${p._id}/low-stock`, { lowStockAt: raw === '' ? null : Number(raw) });
          close();
          refresh(raw === '' ? `${p.name}: low-stock alert turned off.` : `${p.name}: marked low at ${raw} or fewer.`);
        } catch (err) {
          levelError.textContent = errorText(err);
          saveLevel.disabled = false;
        }
      });
      body.append(
        el(
          'div',
          { className: 'inv-level' },
          field('lowStockAt', 'Low-stock alert at', level, 'Shown as Low on this page when stock is at or below this number. Leave empty for no alert.'),
          saveLevel
        ),
        levelError
      );
    }
    body.append(
      el('h3', { className: 'inv-section-title' }, `Stock history (now ${p.stock})`),
      el(
        'table',
        { className: 'ops-table' },
        el(
          'thead',
          {},
          el(
            'tr',
            {},
            el('th', { scope: 'col' }, 'When'),
            el('th', { scope: 'col' }, 'What happened'),
            el('th', { scope: 'col', className: 'ops-num' }, 'Change'),
            el('th', { scope: 'col', className: 'ops-num' }, 'Stock after'),
            el('th', { scope: 'col' }, 'By')
          )
        ),
        historyTable
      )
    );
    foot.append(el('button', { type: 'button', className: 'ops-btn', on: { click: close } }, 'Close'));
    api
      .get(`/inventory/${p._id}/history?limit=100`)
      .then((h) => historyTable.replaceChildren(...(h.items.length ? h.items.map((m) => historyRow(m, false)) : [fullRow(5, el('p', {}, 'No stock changes yet.'))])))
      .catch((err) => historyTable.replaceChildren(fullRow(5, el('p', { className: 'ops-error' }, errorText(err)))));
  };

  for (const input of [levelSelect, branchSelect]) input.addEventListener('change', render);
  search.addEventListener('input', render);
  tbody.replaceChildren(fullRow(5, el('p', {}, 'Loading...')));
  load();
  loadHistory();
})();
