// Messages reports: what app users reported, with a copy of only the reported
// messages. Staff dismiss a report or suspend the person's sending.
(function () {
  'use strict';

  const { el, api, setUpTopBar, openDialog, errorText, when, timeEl } = window.Ops;

  const root = document.getElementById('opsRoot');
  setUpTopBar();

  const notice = (text) => el('div', { className: 'ops-notice', role: 'alert' }, el('p', {}, text));

  if (!window.Session.can('messaging.reports.view')) {
    root.replaceChildren(notice("You don't have access to this."));
    return;
  }
  const canAct = window.Session.can('messaging.reports.act');

  const REASONS = { spam: 'Spam', abuse: 'Harassment or abuse', scam: 'Scam or fraud', other: 'Other' };
  const KINDS = { message: 'Message', person: 'Person', group: 'Group', story: 'Story' };
  const TYPES = { image: 'Photo', video: 'Video', voice: 'Voice message', file: 'Document' };

  const state = { status: 'open', page: 1 };

  const tabButton = (status, label) =>
    el(
      'button',
      { type: 'button', className: 'ops-btn', 'aria-pressed': String(state.status === status), on: { click: () => setStatus(status) } },
      label
    );
  const openTab = tabButton('open', 'Open');
  const closedTab = tabButton('closed', 'Closed');

  const tbody = el('tbody', {});
  const pagerText = el('span', { 'aria-live': 'polite' });
  const prevButton = el('button', { type: 'button', className: 'ops-btn', on: { click: () => goTo(state.page - 1) } }, 'Previous');
  const nextButton = el('button', { type: 'button', className: 'ops-btn', on: { click: () => goTo(state.page + 1) } }, 'Next');

  root.replaceChildren(
    el(
      'header',
      { className: 'ops-header' },
      el(
        'div',
        {},
        el('h1', {}, 'Messages reports'),
        el(
          'p',
          { className: 'ops-subtitle' },
          'Reports from app users. Each holds a copy of only what was reported; staff never see anything else in anyone’s chats. Closed reports are deleted after 180 days.'
        )
      )
    ),
    el(
      'section',
      { className: 'ops-panel', 'aria-label': 'Reports' },
      el('div', { className: 'ops-filters', role: 'group', 'aria-label': 'Show' }, openTab, closedTab),
      el(
        'table',
        { className: 'ops-table' },
        el(
          'thead',
          {},
          el(
            'tr',
            {},
            el('th', { scope: 'col' }, 'Reason'),
            el('th', { scope: 'col' }, 'Reported'),
            el('th', { scope: 'col' }, 'Reported by'),
            el('th', { scope: 'col' }, 'When')
          )
        ),
        tbody
      ),
      el('div', { className: 'ops-pager' }, pagerText, el('div', { className: 'ops-pager-buttons' }, prevButton, nextButton))
    )
  );

  const fullRow = (content) => el('tr', {}, el('td', { colspan: '4', className: 'ops-empty' }, content));

  const person = (p) => (p ? `${p.name}${p.phone && p.phone !== p.name ? ` (${p.phone})` : ''}` : '');

  const reportedLabel = (r) => {
    if (r.kind === 'group') return `Group: ${r.groupTitle || 'Untitled'}`;
    return person(r.reported);
  };

  const suspendedText = (p) => {
    if (!p || !p.suspendedUntil) return null;
    return new Date(p.suspendedUntil).getUTCFullYear() >= 9999 ? 'Suspended, no end date' : `Suspended until ${when(p.suspendedUntil)}`;
  };

  const renderRows = (data) => {
    if (!data.reports.length) {
      tbody.replaceChildren(fullRow(el('p', {}, state.status === 'open' ? 'No open reports.' : 'No closed reports.')));
    } else {
      tbody.replaceChildren(
        ...data.reports.map((r) =>
          el(
            'tr',
            {},
            el(
              'td',
              { className: 'ops-primary-cell' },
              el('button', { type: 'button', className: 'ops-link', on: { click: () => openReport(r.id) } }, REASONS[r.reason] || r.reason),
              el('span', { className: 'ops-cell-sub' }, `${KINDS[r.kind] || r.kind} report`)
            ),
            el(
              'td',
              { 'data-label': 'Reported' },
              reportedLabel(r),
              r.openReportsAgainst > 1 ? el('span', { className: 'ops-cell-sub' }, `${r.openReportsAgainst} open reports`) : null,
              suspendedText(r.reported) ? el('span', { className: 'ops-cell-sub' }, suspendedText(r.reported)) : null
            ),
            el('td', { 'data-label': 'Reported by' }, person(r.reporter)),
            el('td', { 'data-label': 'When', className: 'ops-num' }, timeEl(r.createdAt))
          )
        )
      );
    }
    const first = data.total ? (data.page - 1) * data.pageSize + 1 : 0;
    const last = Math.min(data.total, data.page * data.pageSize);
    pagerText.textContent = data.total ? `${first} to ${last} of ${data.total}` : '';
    prevButton.disabled = data.page <= 1;
    nextButton.disabled = last >= data.total;
  };

  let controller = null;
  const load = async () => {
    if (controller) controller.abort();
    controller = new AbortController();
    tbody.replaceChildren(fullRow(el('p', {}, 'Loading...')));
    try {
      const params = new URLSearchParams({ status: state.status, page: String(state.page) });
      renderRows(await api.get(`/messaging/reports?${params}`, { signal: controller.signal }));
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

  const setStatus = (status) => {
    state.status = status;
    openTab.setAttribute('aria-pressed', String(status === 'open'));
    closedTab.setAttribute('aria-pressed', String(status === 'closed'));
    goTo(1);
  };

  // --- One report -------------------------------------------------------------------

  // Files come through the API with the staff token, then show from a blob URL.
  const evidenceFile = (reportId, item, urls) => {
    const a = item.attachment;
    const box = el('div', { className: 'ops-hint' }, `${TYPES[a.kind] || 'File'}${a.name ? `: ${a.name}` : ''}. Loading...`);
    api
      .blob(`/messaging/reports/${encodeURIComponent(reportId)}/evidence/${item.index}/file`)
      .then((blob) => {
        const url = URL.createObjectURL(new Blob([blob], { type: a.mime }));
        urls.push(url);
        let media;
        if (a.kind === 'image') media = el('img', { src: url, alt: 'Reported photo', className: 'mr-media' });
        else if (a.kind === 'video' || a.kind === 'voice') {
          media = el(a.kind === 'video' ? 'video' : 'audio', { src: url, className: 'mr-media' });
          media.controls = true;
        } else {
          media = el('a', { href: url, className: 'ops-link' }, `Download ${a.name || 'document'}`);
          media.setAttribute('download', 'evidence');
        }
        box.replaceChildren(media);
      })
      .catch(() => box.replaceChildren('This file could not be loaded.'));
    return box;
  };

  const evidenceList = (r, urls) => {
    if (!r.evidence.length) return el('p', { className: 'ops-hint' }, 'No messages were copied with this report.');
    return el(
      'ol',
      { className: 'mr-evidence' },
      r.evidence.map((item) =>
        el(
          'li',
          { className: 'mr-item' },
          el(
            'div',
            { className: 'ops-cell-sub' },
            `${person(item.sender)} · `,
            timeEl(item.createdAt)
          ),
          item.attachment ? evidenceFile(r.id, item, urls) : null,
          item.text ? el('p', { className: 'mr-text' }, item.text) : null
        )
      )
    );
  };

  const resolutionText = (r) => {
    if (r.status === 'open') return null;
    const res = r.resolution || {};
    const what =
      res.action === 'suspended'
        ? new Date(res.until).getUTCFullYear() >= 9999
          ? 'Suspended with no end date'
          : `Suspended until ${when(res.until)}`
        : 'Dismissed';
    return `${what} by ${r.resolvedBy || 'staff'} on ${when(r.resolvedAt)}${res.note ? `. Note: ${res.note}` : ''}`;
  };

  const act = async (d, path, body, errorBox) => {
    errorBox.textContent = '';
    for (const b of d.foot.querySelectorAll('button')) b.disabled = true;
    try {
      await api.post(path, body);
      d.close();
      load();
    } catch (err) {
      errorBox.textContent = errorText(err);
      for (const b of d.foot.querySelectorAll('button')) b.disabled = false;
    }
  };

  const openReport = async (id) => {
    const d = openDialog({ title: 'Report', wide: true });
    const urls = [];
    d.dialog.addEventListener('close', () => urls.forEach((u) => URL.revokeObjectURL(u)));
    d.body.append(el('p', {}, 'Loading...'));
    let r;
    try {
      r = (await api.get(`/messaging/reports/${encodeURIComponent(id)}`)).report;
    } catch (err) {
      d.body.replaceChildren(el('p', { className: 'ops-error', role: 'alert' }, errorText(err)));
      d.foot.append(el('button', { type: 'button', className: 'ops-btn', on: { click: d.close } }, 'Close'));
      return;
    }
    const errorBox = el('p', { className: 'ops-error', role: 'alert' });
    const noteId = `reportNote-${id}`;
    const note = el('textarea', { className: 'ops-input', id: noteId, maxLength: 500, rows: '2' });
    const suspended = suspendedText(r.reported);
    d.body.replaceChildren(...[
      el(
        'dl',
        { className: 'ops-facts' },
        el('dt', {}, 'Reason'),
        el('dd', {}, REASONS[r.reason] || r.reason),
        r.note ? el('dt', {}, 'Their note') : null,
        r.note ? el('dd', { className: 'mr-pre' }, r.note) : null,
        el('dt', {}, 'Reported'),
        el('dd', {}, `${KINDS[r.kind]}: ${reportedLabel(r)}`),
        suspended ? el('dt', {}, 'Account') : null,
        suspended ? el('dd', {}, suspended) : null,
        r.openReportsAgainst > 1 ? el('dt', {}, 'Open reports') : null,
        r.openReportsAgainst > 1 ? el('dd', { className: 'ops-num' }, String(r.openReportsAgainst)) : null,
        el('dt', {}, 'Reported by'),
        el('dd', {}, person(r.reporter)),
        el('dt', {}, 'When'),
        el('dd', { className: 'ops-num' }, when(r.createdAt)),
        resolutionText(r) ? el('dt', {}, 'Outcome') : null,
        resolutionText(r) ? el('dd', {}, resolutionText(r)) : null
      ),
      el('section', { className: 'ops-section' }, el('h3', {}, r.kind === 'story' ? 'Reported story' : 'Reported messages'), evidenceList(r, urls)),
      r.status === 'open' && canAct
        ? el('div', { className: 'ops-field' }, el('label', { for: noteId }, 'Note for the record (optional)'), note)
        : null,
      errorBox
    ].filter(Boolean));

    const close = el('button', { type: 'button', className: 'ops-btn', on: { click: d.close } }, 'Close');
    if (r.status !== 'open' || !canAct) {
      if (canAct && r.reported && r.reported.suspendedUntil) {
        d.foot.append(
          el(
            'button',
            {
              type: 'button',
              className: 'ops-btn',
              on: {
                click: () => {
                  if (window.confirm(`Lift the suspension for ${r.reported.name}? They can send messages and post stories again at once.`)) {
                    act(d, `/messaging/users/${encodeURIComponent(r.reported.id)}/unsuspend`, {}, errorBox);
                  }
                },
              },
            },
            'Lift suspension'
          )
        );
      }
      d.foot.append(close);
      return;
    }

    const dismiss = el(
      'button',
      { type: 'button', className: 'ops-btn', on: { click: () => act(d, `/messaging/reports/${encodeURIComponent(r.id)}/dismiss`, { note: note.value }, errorBox) } },
      'Dismiss'
    );
    d.foot.append(close, dismiss);
    if (r.reported) {
      const days = el(
        'select',
        { className: 'ops-input mr-days', 'aria-label': 'Suspension length' },
        el('option', { value: '7' }, '7 days'),
        el('option', { value: '30' }, '30 days'),
        el('option', { value: '0' }, 'No end date')
      );
      const suspend = el(
        'button',
        {
          type: 'button',
          className: 'ops-btn ops-btn-danger',
          on: {
            click: () => {
              const label = days.options[days.selectedIndex].text.toLowerCase();
              if (!window.confirm(`Suspend ${r.reported.name} from sending messages (${label})? They can still read their chats, and their stories are hidden meanwhile.`)) return;
              act(d, `/messaging/reports/${encodeURIComponent(r.id)}/suspend`, { days: Number(days.value), note: note.value }, errorBox);
            },
          },
        },
        'Suspend sending'
      );
      d.foot.append(days, suspend);
    }
  };

  load();
})();
