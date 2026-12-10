// Branches page: list, add, edit, deactivate/reactivate and delete branches. The server
// limits everyone to their own branches and checks every permission again.
(function () {
  'use strict';

  const { el, api, setUpTopBar, openDialog, errorText, timeEl } = window.Ops;
  const can = (perm) => window.Session.can(perm);

  const root = document.getElementById('opsRoot');
  setUpTopBar();

  const notice = (text) => el('div', { className: 'ops-notice', role: 'alert' }, el('p', {}, text));

  if (!can('branches.view')) {
    root.replaceChildren(notice("You don't have access to this."));
    return;
  }

  const tbody = el('tbody', {});
  const summary = el('p', { className: 'ops-subtitle', 'aria-live': 'polite' });
  const addButton = can('branches.create')
    ? el('button', { type: 'button', className: 'ops-btn ops-btn-primary', on: { click: () => openForm(null) } }, 'Add branch')
    : null;

  root.replaceChildren(
    el(
      'header',
      { className: 'ops-header' },
      el('div', {}, el('h1', {}, 'Branches'), el('p', { className: 'ops-subtitle' }, 'Where the shop operates. Staff only see the branches they are assigned to.')),
      addButton
    ),
    el(
      'section',
      { className: 'ops-panel', 'aria-label': 'Branches' },
      el(
        'table',
        { className: 'ops-table' },
        el(
          'thead',
          {},
          el(
            'tr',
            {},
            el('th', { scope: 'col' }, 'Branch'),
            el('th', { scope: 'col' }, 'Location'),
            el('th', { scope: 'col' }, 'Manager'),
            el('th', { scope: 'col', className: 'ops-num' }, 'Staff'),
            el('th', { scope: 'col', className: 'ops-num' }, 'Products'),
            el('th', { scope: 'col' }, 'Status')
          )
        ),
        tbody
      ),
      el('div', { className: 'ops-pager' }, summary)
    )
  );

  const fullRow = (content) => el('tr', {}, el('td', { colspan: '6', className: 'ops-empty' }, content));

  const statusBadge = (b) =>
    b.isActive ? el('span', { className: 'ops-badge ops-badge-active' }, 'Active') : el('span', { className: 'ops-badge ops-badge-disabled' }, 'Inactive');

  let branches = [];

  const render = () => {
    if (!branches.length) {
      tbody.replaceChildren(fullRow(el('p', {}, 'You are not assigned to any branch yet. Ask the shop owner to assign you.')));
      summary.textContent = '';
      return;
    }
    tbody.replaceChildren(
      ...branches.map((b) =>
        el(
          'tr',
          {},
          el(
            'td',
            { className: 'ops-primary-cell' },
            el('button', { type: 'button', className: 'ops-link', on: { click: () => openDetail(b.id) } }, b.name),
            el('span', { className: 'ops-cell-sub' }, [b.code, b.isHeadOffice ? 'Head office' : null].filter(Boolean).join(' · '))
          ),
          el('td', { 'data-label': 'Location' }, b.location),
          el('td', { 'data-label': 'Manager' }, b.manager || el('span', { className: 'ops-cell-sub' }, 'Not set')),
          el('td', { 'data-label': 'Staff', className: 'ops-num' }, String(b.staffCount)),
          el('td', { 'data-label': 'Products', className: 'ops-num' }, String(b.productCount)),
          el('td', { 'data-label': 'Status' }, statusBadge(b))
        )
      )
    );
    const active = branches.filter((b) => b.isActive).length;
    summary.textContent = `${branches.length} ${branches.length === 1 ? 'branch' : 'branches'}, ${active} active`;
  };

  const load = async () => {
    tbody.replaceChildren(fullRow(el('p', {}, 'Loading...')));
    try {
      const data = await api.get('/branches');
      branches = data.items;
      render();
    } catch (err) {
      if (err && err.status === 403) {
        root.replaceChildren(notice("You don't have access to this."));
        return;
      }
      tbody.replaceChildren(
        fullRow(el('div', {}, el('p', {}, errorText(err)), el('p', {}, el('button', { type: 'button', className: 'ops-btn', on: { click: load } }, 'Try again'))))
      );
    }
  };

  const field = (id, label, input, hint) =>
    el('div', { className: 'ops-field' }, el('label', { for: id }, label), input, hint ? el('p', { className: 'ops-hint' }, hint) : null);

  const busy = (button, text) => {
    const original = button.textContent;
    button.disabled = true;
    button.textContent = text;
    return () => {
      button.disabled = false;
      button.textContent = original;
    };
  };

  // Add (branch = null) or edit a branch.
  const openForm = (branch, onSaved) => {
    const d = openDialog({ title: branch ? `Edit ${branch.name}` : 'Add branch' });
    const input = (id, value, extra = {}) => el('input', { className: 'ops-input', id, value: value || '', autocomplete: 'off', ...extra });
    const name = input('branchName', branch && branch.name, { maxLength: 120 });
    const code = input('branchCode', branch && branch.code, { maxLength: 20, spellcheck: 'false' });
    const location = input('branchLocation', branch && branch.location, { maxLength: 300 });
    const phone = input('branchPhone', branch && branch.phone, { maxLength: 40, type: 'tel', inputmode: 'tel' });
    const manager = input('branchManager', branch && branch.manager, { maxLength: 120 });
    const error = el('p', { className: 'ops-error', role: 'alert' });
    const save = el('button', { type: 'submit', className: 'ops-btn ops-btn-primary' }, branch ? 'Save changes' : 'Add branch');
    const form = el(
      'form',
      { className: 'ops-dialog-body', id: 'branchForm', on: { submit: (e) => submit(e) } },
      field('branchName', 'Name', name),
      field('branchLocation', 'Location', location, 'Street or area, and town.'),
      field('branchCode', 'Code (optional)', code, 'A short label such as HRE-01. Letters, numbers and dashes.'),
      field('branchPhone', 'Phone (optional)', phone),
      field('branchManager', 'Manager (optional)', manager, 'Who runs this branch day to day.'),
      error
    );
    d.body.replaceWith(form);
    save.setAttribute('form', 'branchForm');
    d.foot.append(el('button', { type: 'button', className: 'ops-btn', on: { click: d.close } }, 'Cancel'), save);
    name.focus();

    const submit = async (e) => {
      e.preventDefault();
      error.textContent = '';
      if (!name.value.trim()) {
        error.textContent = 'Enter a branch name.';
        name.focus();
        return;
      }
      if (!location.value.trim()) {
        error.textContent = 'Enter where the branch is.';
        location.focus();
        return;
      }
      const body = {
        name: name.value.trim(),
        location: location.value.trim(),
        code: code.value.trim(),
        phone: phone.value.trim(),
        manager: manager.value.trim(),
      };
      const done = busy(save, 'Saving...');
      try {
        const saved = branch ? await api.patch(`/branches/${branch.id}`, body) : await api.post('/branches', body);
        d.close();
        await load();
        if (onSaved) onSaved(saved);
      } catch (err) {
        error.textContent = errorText(err);
        done();
      }
    };
  };

  const openDetail = (id) => {
    const branch = branches.find((b) => b.id === id);
    if (!branch) return;
    const d = openDialog({ title: branch.name });
    const actionError = el('p', { className: 'ops-error', role: 'alert' });
    const reopen = () => {
      d.close();
      openDetail(id);
    };

    d.body.append(
      el(
        'dl',
        { className: 'ops-facts' },
        el('dt', {}, 'Status'),
        el('dd', {}, statusBadge(branch), branch.isHeadOffice ? ' ' : null, branch.isHeadOffice ? el('span', { className: 'ops-badge' }, 'Head office') : null),
        el('dt', {}, 'Location'),
        el('dd', {}, branch.location),
        el('dt', {}, 'Code'),
        el('dd', {}, branch.code || 'Not set'),
        el('dt', {}, 'Phone'),
        el('dd', {}, branch.phone || 'Not set'),
        el('dt', {}, 'Manager'),
        el('dd', {}, branch.manager || 'Not set'),
        el('dt', {}, 'Staff'),
        el('dd', { className: 'ops-num' }, String(branch.staffCount)),
        el('dt', {}, 'Products'),
        el('dd', { className: 'ops-num' }, String(branch.productCount)),
        el('dt', {}, 'Added'),
        el('dd', { className: 'ops-num' }, timeEl(branch.createdAt, 'Unknown'))
      )
    );
    if (branch.isHeadOffice) {
      d.body.append(el('p', { className: 'ops-hint' }, 'Products and orders without a branch belong to the head office. It cannot be deactivated or deleted.'));
    }

    const actions = [];
    if (can('branches.edit')) {
      actions.push(el('button', { type: 'button', className: 'ops-btn', on: { click: () => { d.close(); openForm(branch); } } }, 'Edit details'));
      if (!branch.isHeadOffice) {
        if (branch.isActive) {
          actions.push(el('button', { type: 'button', className: 'ops-btn ops-btn-danger', on: { click: () => { d.close(); confirmDeactivate(branch); } } }, 'Deactivate'));
        } else {
          const button = el('button', { type: 'button', className: 'ops-btn' }, 'Reactivate');
          button.addEventListener('click', async () => {
            actionError.textContent = '';
            const done = busy(button, 'Reactivating...');
            try {
              await api.post(`/branches/${branch.id}/activate`, {});
              await load();
              reopen();
            } catch (err) {
              actionError.textContent = errorText(err);
              done();
            }
          });
          actions.push(button);
        }
      }
    }
    if (can('branches.delete') && !branch.isHeadOffice) {
      actions.push(el('button', { type: 'button', className: 'ops-btn ops-btn-danger', on: { click: () => { d.close(); confirmDelete(branch); } } }, 'Delete'));
    }
    if (actions.length) d.body.append(el('section', { className: 'ops-section' }, el('h3', {}, 'Actions'), el('div', { className: 'ops-actions' }, actions), actionError));
    d.foot.append(el('button', { type: 'button', className: 'ops-btn', on: { click: d.close } }, 'Close'));
  };

  const confirmDeactivate = (branch) => {
    const d = openDialog({ title: `Deactivate ${branch.name}?` });
    const reason = el('textarea', { className: 'ops-input', id: 'deactivateReason', rows: '3', maxLength: 500 });
    const error = el('p', { className: 'ops-error', role: 'alert' });
    d.body.append(
      el('p', {}, 'It stops taking new products. Its products, orders and history stay as they are, and you can reactivate it at any time.'),
      field('deactivateReason', 'Reason (recorded in the activity log)', reason),
      error
    );
    const confirm = el('button', { type: 'button', className: 'ops-btn ops-btn-danger' }, 'Deactivate');
    confirm.addEventListener('click', async () => {
      error.textContent = '';
      const done = busy(confirm, 'Deactivating...');
      try {
        await api.post(`/branches/${branch.id}/deactivate`, { reason: reason.value.trim() || undefined });
        d.close();
        load();
      } catch (err) {
        error.textContent = errorText(err);
        done();
      }
    });
    d.foot.append(el('button', { type: 'button', className: 'ops-btn', on: { click: d.close } }, 'Cancel'), confirm);
  };

  const confirmDelete = (branch) => {
    const d = openDialog({ title: `Delete ${branch.name}?` });
    const error = el('p', { className: 'ops-error', role: 'alert' });
    d.body.append(
      el('p', {}, 'Only for a branch added by mistake. A branch with products, orders or staff cannot be deleted: deactivate it instead.'),
      el('p', {}, 'This cannot be undone.'),
      error
    );
    const confirm = el('button', { type: 'button', className: 'ops-btn ops-btn-danger' }, 'Delete branch');
    confirm.addEventListener('click', async () => {
      error.textContent = '';
      const done = busy(confirm, 'Deleting...');
      try {
        await api.del(`/branches/${branch.id}`);
        d.close();
        load();
      } catch (err) {
        error.textContent = errorText(err);
        done();
      }
    });
    d.foot.append(el('button', { type: 'button', className: 'ops-btn', on: { click: d.close } }, 'Cancel'), confirm);
  };

  load();
})();
