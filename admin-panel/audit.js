// Activity log: every recorded staff action, newest first, with filters and a before/after view.
// The log is append-only on the server; this page only reads it.
(function () {
  'use strict';

  const { el, api, setUpTopBar, openDialog, errorText, actionLabel, when, timeEl } = window.Ops;

  const PAGE_SIZE = 50;
  const root = document.getElementById('opsRoot');
  setUpTopBar();

  const notice = (text) => el('div', { className: 'ops-notice', role: 'alert' }, el('p', {}, text));

  if (!window.Session.can('audit.view')) {
    root.replaceChildren(notice("You don't have access to this."));
    return;
  }

  const initial = new URLSearchParams(window.location.search);
  const state = {
    actor: initial.get('actor') || '',
    action: '',
    resourceType: '',
    from: '',
    to: '',
    page: 1,
  };

  const select = (id, allLabel) => el('select', { className: 'ops-input', id }, el('option', { value: '' }, allLabel));
  const actorSelect = select('logActor', 'Everyone');
  const actionSelect = select('logAction', 'All actions');
  const typeSelect = select('logType', 'Everything');
  const fromInput = el('input', { className: 'ops-input', type: 'date', id: 'logFrom' });
  const toInput = el('input', { className: 'ops-input', type: 'date', id: 'logTo' });
  const resetButton = el('button', { type: 'button', className: 'ops-btn' }, 'Clear filters');

  const tbody = el('tbody', {});
  const pagerText = el('span', { 'aria-live': 'polite' });
  const prevButton = el('button', { type: 'button', className: 'ops-btn', on: { click: () => goTo(state.page - 1) } }, 'Previous');
  const nextButton = el('button', { type: 'button', className: 'ops-btn', on: { click: () => goTo(state.page + 1) } }, 'Next');

  const field = (id, label, input) => el('div', { className: 'ops-field' }, el('label', { for: id }, label), input);

  root.replaceChildren(
    el(
      'header',
      { className: 'ops-header' },
      el(
        'div',
        {},
        el('h1', {}, 'Activity log'),
        el('p', { className: 'ops-subtitle' }, 'Every change made in Shop Admin: who did it, what changed and when. Entries cannot be edited or deleted.')
      )
    ),
    el(
      'section',
      { className: 'ops-panel', 'aria-label': 'Activity' },
      el(
        'div',
        { className: 'ops-filters' },
        field('logActor', 'Who', actorSelect),
        field('logAction', 'Action', actionSelect),
        field('logType', 'Area', typeSelect),
        field('logFrom', 'From', fromInput),
        field('logTo', 'To', toInput),
        el('div', { className: 'ops-field' }, resetButton)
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
            el('th', { scope: 'col' }, 'Action'),
            el('th', { scope: 'col' }, 'Who'),
            el('th', { scope: 'col' }, 'Item'),
            el('th', { scope: 'col' }, 'When')
          )
        ),
        tbody
      ),
      el('div', { className: 'ops-pager' }, pagerText, el('div', { className: 'ops-pager-buttons' }, prevButton, nextButton))
    )
  );

  const TYPE_LABELS = {
    staff: 'Staff',
    product: 'Products',
    category: 'Categories',
    faq: 'FAQs',
    shop: 'Shops',
    banner: 'Banners',
    voucher: 'Vouchers',
    order: 'Orders',
    upload: 'Uploads',
  };
  const typeLabel = (t) => TYPE_LABELS[t] || (t ? t.charAt(0).toUpperCase() + t.slice(1) : '');

  const fullRow = (content) => el('tr', {}, el('td', { colspan: '4', className: 'ops-empty' }, content));

  const renderRows = (data) => {
    if (!data.items.length) {
      const filtered = state.actor || state.action || state.resourceType || state.from || state.to;
      tbody.replaceChildren(fullRow(el('p', {}, filtered ? 'Nothing matches these filters.' : 'No activity recorded yet.')));
    } else {
      tbody.replaceChildren(
        ...data.items.map((entry) =>
          el(
            'tr',
            {},
            el(
              'td',
              { className: 'ops-primary-cell' },
              el('button', { type: 'button', className: 'ops-link', on: { click: () => openEntry(entry) } }, actionLabel(entry.action)),
              entry.reason ? el('span', { className: 'ops-cell-sub' }, entry.reason) : null
            ),
            el('td', { 'data-label': 'Who' }, entry.actorUsername || 'System'),
            el(
              'td',
              { 'data-label': 'Item' },
              typeLabel(entry.resourceType),
              entry.resourceId ? el('span', { className: 'ops-cell-sub' }, entry.resourceId) : null
            ),
            el('td', { 'data-label': 'When', className: 'ops-num' }, timeEl(entry.timestamp))
          )
        )
      );
    }
    const first = data.total ? (data.page - 1) * data.limit + 1 : 0;
    const last = Math.min(data.total, data.page * data.limit);
    pagerText.textContent = data.total ? `${first} to ${last} of ${data.total}` : '';
    prevButton.disabled = data.page <= 1;
    nextButton.disabled = data.page >= data.totalPages;
  };

  let controller = null;
  const load = async () => {
    if (controller) controller.abort();
    controller = new AbortController();
    const params = new URLSearchParams({ page: String(state.page), limit: String(PAGE_SIZE) });
    for (const key of ['actor', 'action', 'resourceType', 'from', 'to']) if (state[key]) params.set(key, state[key]);
    tbody.replaceChildren(fullRow(el('p', {}, 'Loading...')));
    try {
      renderRows(await api.get(`/audit?${params}`, { signal: controller.signal }));
    } catch (err) {
      if (err && err.name === 'AbortError') return;
      if (err && err.status === 403) {
        root.replaceChildren(notice("You don't have access to this."));
        return;
      }
      tbody.replaceChildren(
        fullRow(el('div', {}, el('p', {}, errorText(err)), el('p', {}, el('button', { type: 'button', className: 'ops-btn', on: { click: load } }, 'Try again'))))
      );
    }
  };

  const goTo = (page) => {
    state.page = Math.max(1, page);
    load();
  };

  const bind = (input, key) =>
    input.addEventListener('change', () => {
      state[key] = input.value;
      goTo(1);
    });
  bind(actorSelect, 'actor');
  bind(actionSelect, 'action');
  bind(typeSelect, 'resourceType');
  bind(fromInput, 'from');
  bind(toInput, 'to');
  resetButton.addEventListener('click', () => {
    for (const [input, key] of [[actorSelect, 'actor'], [actionSelect, 'action'], [typeSelect, 'resourceType'], [fromInput, 'from'], [toInput, 'to']]) {
      input.value = '';
      state[key] = '';
    }
    goTo(1);
  });

  // --- Entry detail ---------------------------------------------------------------

  const show = (value) => {
    if (value === undefined) return el('span', { className: 'ops-cell-sub' }, 'Not set');
    if (value === null || value === '') return el('span', { className: 'ops-cell-sub' }, 'Empty');
    if (typeof value === 'object') return el('code', {}, JSON.stringify(value, null, 2));
    return String(value);
  };

  const changesTable = (before, after) => {
    const b = before && typeof before === 'object' ? before : {};
    const a = after && typeof after === 'object' ? after : {};
    const keys = [...new Set([...Object.keys(b), ...Object.keys(a)])];
    if (!keys.length) return el('p', { className: 'ops-hint' }, 'No field changes recorded for this action.');
    return el(
      'table',
      { className: 'ops-diff' },
      el('thead', {}, el('tr', {}, el('th', { scope: 'col' }, 'Field'), el('th', { scope: 'col' }, 'Before'), el('th', { scope: 'col' }, 'After'))),
      el(
        'tbody',
        {},
        keys.map((k) => el('tr', {}, el('th', { scope: 'row' }, k), el('td', {}, show(b[k])), el('td', {}, show(a[k]))))
      )
    );
  };

  const openEntry = (entry) => {
    const d = openDialog({ title: actionLabel(entry.action), wide: true });
    d.body.append(
      el(
        'dl',
        { className: 'ops-facts' },
        el('dt', {}, 'Who'),
        el('dd', {}, entry.actorUsername || 'System'),
        el('dt', {}, 'When'),
        el('dd', { className: 'ops-num' }, when(entry.timestamp)),
        el('dt', {}, 'Item'),
        el('dd', {}, [typeLabel(entry.resourceType), entry.resourceId].filter(Boolean).join(' ')),
        entry.reason ? el('dt', {}, 'Reason') : null,
        entry.reason ? el('dd', {}, entry.reason) : null,
        entry.ipAddress ? el('dt', {}, 'IP address') : null,
        entry.ipAddress ? el('dd', { className: 'ops-num' }, entry.ipAddress) : null,
        entry.userAgent ? el('dt', {}, 'Device') : null,
        entry.userAgent ? el('dd', {}, entry.userAgent) : null
      ),
      el('section', { className: 'ops-section' }, el('h3', {}, 'Changes'), changesTable(entry.before, entry.after))
    );
    d.foot.append(el('button', { type: 'button', className: 'ops-btn', on: { click: d.close } }, 'Close'));
  };

  // --- Start ------------------------------------------------------------------------

  const start = async () => {
    try {
      const facets = await api.get('/audit/facets');
      for (const a of facets.actors) actorSelect.appendChild(el('option', { value: a.id }, a.username));
      for (const a of facets.actions) actionSelect.appendChild(el('option', { value: a }, actionLabel(a)));
      for (const t of facets.resourceTypes) typeSelect.appendChild(el('option', { value: t }, typeLabel(t)));
    } catch (err) {
      // Filters stay at "all"; the list still loads.
    }
    // A link from the Staff page can pre-select a person, even one with no entries yet.
    if (state.actor && ![...actorSelect.options].some((o) => o.value === state.actor)) state.actor = '';
    actorSelect.value = state.actor;
    load();
  };

  start();
})();
