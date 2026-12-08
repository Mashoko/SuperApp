// Shared pieces for the Staff and Activity log pages: top bar, API client, dialogs and
// labels. Builds every node with KycLib.el(), so server data only reaches the page as text.
(function () {
  'use strict';

  const { el, createApi, formatDateTime } = window.KycLib;

  const signOut = () => {
    localStorage.removeItem('token');
    localStorage.removeItem('user');
    window.location.href = 'login.html';
  };

  const setUpTopBar = () => {
    const logoutButton = document.getElementById('logoutButton');
    if (logoutButton) logoutButton.addEventListener('click', signOut);

    const menuButton = document.getElementById('menuButton');
    if (menuButton) {
      menuButton.setAttribute('aria-expanded', 'false');
      menuButton.addEventListener('click', () => {
        if (typeof window.toggleSidebar === 'function') window.toggleSidebar();
        const sidebar = document.getElementById('sidebar');
        menuButton.setAttribute('aria-expanded', String(!!(sidebar && sidebar.classList.contains('active'))));
      });
    }

    const user = window.Session.user();
    const info = document.getElementById('userInfo');
    if (info && user && typeof user.username === 'string') {
      info.replaceChildren(
        el('span', { className: 'avatar', 'aria-hidden': 'true' }, user.username.charAt(0).toUpperCase()),
        el('span', {}, user.username)
      );
    }
  };

  const api = createApi({
    baseUrl: `${CONFIG.API_URL}/admin`,
    getToken: () => localStorage.getItem('token'),
    onUnauthorized: signOut,
  });

  const closeIcon = () => {
    const ns = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(ns, 'svg');
    svg.setAttribute('width', '20');
    svg.setAttribute('height', '20');
    svg.setAttribute('viewBox', '0 0 24 24');
    svg.setAttribute('fill', 'none');
    svg.setAttribute('stroke', 'currentColor');
    svg.setAttribute('stroke-width', '2');
    svg.setAttribute('stroke-linecap', 'round');
    svg.setAttribute('aria-hidden', 'true');
    for (const [x1, y1, x2, y2] of [[6, 6, 18, 18], [18, 6, 6, 18]]) {
      const line = document.createElementNS(ns, 'line');
      line.setAttribute('x1', x1);
      line.setAttribute('y1', y1);
      line.setAttribute('x2', x2);
      line.setAttribute('y2', y2);
      svg.appendChild(line);
    }
    return svg;
  };

  let dialogSeq = 0;
  // A modal dialog with a title, body and footer. Returns its parts; the dialog removes
  // itself from the page when closed.
  const openDialog = ({ title, wide = false }) => {
    dialogSeq += 1;
    const titleId = `ops-dialog-title-${dialogSeq}`;
    const body = el('div', { className: 'ops-dialog-body' });
    const foot = el('div', { className: 'ops-dialog-foot' });
    const dialog = el(
      'dialog',
      { className: wide ? 'ops-dialog ops-dialog-wide' : 'ops-dialog', 'aria-labelledby': titleId },
      el(
        'div',
        { className: 'ops-dialog-head' },
        el('h2', { id: titleId }, title),
        el('button', { type: 'button', className: 'ops-close', 'aria-label': 'Close', on: { click: () => dialog.close() } }, closeIcon())
      ),
      body,
      foot
    );
    dialog.addEventListener('close', () => dialog.remove());
    document.body.appendChild(dialog);
    dialog.showModal();
    return { dialog, body, foot, close: () => dialog.close() };
  };

  const errorText = (err) => (err && err.message ? err.message : 'Something went wrong. Try again.');

  const STATUS = {
    active: ['Active', 'ops-badge-active'],
    disabled: ['Disabled', 'ops-badge-disabled'],
    pending_invitation: ['Invited', 'ops-badge-pending'],
  };
  const statusBadge = (status) => {
    const [label, cls] = STATUS[status] || [String(status || ''), ''];
    return el('span', { className: `ops-badge ${cls}` }, label);
  };

  // Turns STAFF_ROLES_CHANGED into "Staff roles changed".
  const actionLabel = (action) => {
    const text = String(action || '').toLowerCase().replace(/_/g, ' ');
    return text.charAt(0).toUpperCase() + text.slice(1);
  };

  const when = (iso) => (iso ? formatDateTime(iso) : '');

  const timeEl = (iso, fallback = '') =>
    iso ? el('time', { datetime: new Date(iso).toISOString() }, formatDateTime(iso)) : fallback;

  window.Ops = { el, api, setUpTopBar, openDialog, errorText, statusBadge, actionLabel, when, timeEl, signOut };
})();
