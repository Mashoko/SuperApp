// Staff page: list, add, edit, roles, disable/reactivate, set-password links and activity.
// The server checks every permission again; the buttons shown here only follow them.
(function () {
  'use strict';

  const { el, api, setUpTopBar, openDialog, errorText, statusBadge, actionLabel, when, timeEl } = window.Ops;
  const can = (perm) => window.Session.can(perm);

  const PAGE_SIZE = 25;
  const SEARCH_DELAY_MS = 300;

  const root = document.getElementById('opsRoot');
  setUpTopBar();

  const state = { q: '', status: '', role: '', page: 1 };
  let roleInfo = { roles: [], byKey: new Map() };
  // Branches the signed-in person can see (empty without branches.view).
  let branchList = [];
  let myAllBranches = false;
  const branchName = (id) => {
    const b = branchList.find((x) => x.id === id);
    return b ? b.name : 'A branch you cannot see';
  };
  const isOwnerAccount = (staff) => (staff.roles || []).includes('owner');
  const branchSummary = (staff) => {
    if (isOwnerAccount(staff) || staff.allBranches) return 'All branches';
    if (!staff.assignedBranches || !staff.assignedBranches.length) return 'None yet';
    return staff.assignedBranches.map(branchName).join(', ');
  };
  let listController = null;

  const myId = () => {
    const u = window.Session.user();
    return u && u.id ? String(u.id) : null;
  };

  const myPermissions = () => window.Session.permissions();

  const permissionsOf = (roles) => {
    const set = new Set();
    for (const key of roles || []) {
      const role = roleInfo.byKey.get(key);
      if (role) role.permissions.forEach((p) => set.add(p));
    }
    return set;
  };

  // Mirrors the server: you can grant a role, or manage a person, only when you already
  // hold every permission involved.
  const holdsAll = (perms) => {
    const mine = myPermissions();
    return [...perms].every((p) => mine.has(p));
  };
  const canGrant = (roleKey) => holdsAll(permissionsOf([roleKey]));
  const canManage = (staff) => holdsAll(permissionsOf(staff.roles));

  const roleName = (key) => (roleInfo.byKey.get(key) ? roleInfo.byKey.get(key).name : key);

  // --- Layout ------------------------------------------------------------------

  const notice = (...lines) => el('div', { className: 'ops-notice', role: 'alert' }, lines.map((l) => el('p', {}, l)));

  if (!can('staff.view')) {
    root.replaceChildren(notice("You don't have access to this."));
    return;
  }

  const searchInput = el('input', {
    className: 'ops-input',
    type: 'search',
    id: 'staffSearch',
    placeholder: 'Name, username or email',
    autocomplete: 'off',
    maxLength: 80,
  });
  const statusSelect = el(
    'select',
    { className: 'ops-input', id: 'staffStatus' },
    el('option', { value: '' }, 'All statuses'),
    el('option', { value: 'active' }, 'Active'),
    el('option', { value: 'pending_invitation' }, 'Invited'),
    el('option', { value: 'disabled' }, 'Disabled')
  );
  const roleSelect = el('select', { className: 'ops-input', id: 'staffRole' }, el('option', { value: '' }, 'All roles'));

  const tbody = el('tbody', {});
  const pagerText = el('span', { 'aria-live': 'polite' });
  const prevButton = el('button', { type: 'button', className: 'ops-btn', on: { click: () => goTo(state.page - 1) } }, 'Previous');
  const nextButton = el('button', { type: 'button', className: 'ops-btn', on: { click: () => goTo(state.page + 1) } }, 'Next');

  const addButton =
    can('staff.create') && can('staff.roles.assign')
      ? el('button', { type: 'button', className: 'ops-btn ops-btn-primary', on: { click: () => openCreate() } }, 'Add staff member')
      : null;

  root.replaceChildren(
    el(
      'header',
      { className: 'ops-header' },
      el(
        'div',
        {},
        el('h1', {}, 'Staff'),
        el('p', { className: 'ops-subtitle' }, 'Who can sign in to Shop Admin, and what each person can do.')
      ),
      addButton
    ),
    el(
      'section',
      { className: 'ops-panel', 'aria-label': 'Staff accounts' },
      el(
        'div',
        { className: 'ops-filters' },
        el('div', { className: 'ops-field ops-field-grow' }, el('label', { for: 'staffSearch' }, 'Search'), searchInput),
        el('div', { className: 'ops-field' }, el('label', { for: 'staffStatus' }, 'Status'), statusSelect),
        el('div', { className: 'ops-field' }, el('label', { for: 'staffRole' }, 'Role'), roleSelect)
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
            el('th', { scope: 'col' }, 'Name'),
            el('th', { scope: 'col' }, 'Roles'),
            el('th', { scope: 'col' }, 'Status'),
            el('th', { scope: 'col' }, 'Last sign-in'),
            el('th', { scope: 'col' }, 'Added')
          )
        ),
        tbody
      ),
      el('div', { className: 'ops-pager' }, pagerText, el('div', { className: 'ops-pager-buttons' }, prevButton, nextButton))
    )
  );

  // --- List --------------------------------------------------------------------

  const fullRow = (content) => el('tr', {}, el('td', { colspan: '5', className: 'ops-empty' }, content));

  const renderSkeleton = () => {
    tbody.replaceChildren(
      ...Array.from({ length: 4 }, () =>
        el('tr', { 'aria-hidden': 'true' }, Array.from({ length: 5 }, () => el('td', {}, el('span', { className: 'ops-skeleton' }))))
      )
    );
  };

  const renderRows = (data) => {
    if (!data.items.length) {
      const filtered = state.q || state.status || state.role;
      tbody.replaceChildren(fullRow(el('p', {}, filtered ? 'No staff match these filters.' : 'No staff accounts yet.')));
    } else {
      tbody.replaceChildren(
        ...data.items.map((s) =>
          el(
            'tr',
            {},
            el(
              'td',
              { className: 'ops-primary-cell' },
              el('button', { type: 'button', className: 'ops-link', on: { click: () => openDetail(s.id) } }, s.name || s.username),
              el('span', { className: 'ops-cell-sub' }, s.name ? s.username : s.email || '')
            ),
            el('td', { 'data-label': 'Roles' }, el('div', { className: 'ops-roles' }, s.roles.map((r) => el('span', { className: 'ops-badge' }, roleName(r))))),
            el('td', { 'data-label': 'Status' }, statusBadge(s.status)),
            el('td', { 'data-label': 'Last sign-in', className: 'ops-num' }, timeEl(s.lastLoginAt, 'Never')),
            el('td', { 'data-label': 'Added', className: 'ops-num' }, timeEl(s.createdAt, ''))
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

  const load = async () => {
    if (listController) listController.abort();
    listController = new AbortController();
    const params = new URLSearchParams({ page: String(state.page), limit: String(PAGE_SIZE) });
    if (state.q) params.set('q', state.q);
    if (state.status) params.set('status', state.status);
    if (state.role) params.set('role', state.role);
    renderSkeleton();
    try {
      const data = await api.get(`/staff?${params}`, { signal: listController.signal });
      renderRows(data);
    } catch (err) {
      if (err && err.name === 'AbortError') return;
      if (err && err.status === 403) {
        root.replaceChildren(notice("You don't have access to this."));
        return;
      }
      tbody.replaceChildren(
        fullRow(
          el(
            'div',
            {},
            el('p', {}, errorText(err)),
            el('p', {}, el('button', { type: 'button', className: 'ops-btn', on: { click: load } }, 'Try again'))
          )
        )
      );
    }
  };

  const goTo = (page) => {
    state.page = Math.max(1, page);
    load();
  };

  let searchTimer = null;
  searchInput.addEventListener('input', () => {
    clearTimeout(searchTimer);
    searchTimer = setTimeout(() => {
      state.q = searchInput.value.trim();
      goTo(1);
    }, SEARCH_DELAY_MS);
  });
  statusSelect.addEventListener('change', () => {
    state.status = statusSelect.value;
    goTo(1);
  });
  roleSelect.addEventListener('change', () => {
    state.role = roleSelect.value;
    goTo(1);
  });

  // --- Shared form pieces --------------------------------------------------------

  const field = (id, labelText, input, hint) =>
    el('div', { className: 'ops-field' }, el('label', { for: id }, labelText), input, hint ? el('p', { className: 'ops-hint' }, hint) : null);

  // Checkboxes for every role. Roles the signed-in person cannot grant are locked.
  const rolePicker = (selected, idPrefix, { hideLegend = false } = {}) => {
    const inputs = [];
    const options = roleInfo.roles.map((role) => {
      const grantable = canGrant(role.key);
      const input = el('input', {
        type: 'checkbox',
        value: role.key,
        id: `${idPrefix}-${role.key}`,
        checked: selected.includes(role.key),
        disabled: !grantable,
      });
      inputs.push(input);
      return el(
        'label',
        { className: grantable ? 'ops-role-option' : 'ops-role-option is-locked', for: `${idPrefix}-${role.key}` },
        input,
        el('span', { className: 'ops-role-name' }, role.name),
        el('span', { className: 'ops-role-desc' }, grantable ? role.description : `${role.description} Only someone with all of this access can grant it.`)
      );
    });
    const fieldset = el('fieldset', { className: 'ops-role-list' }, el('legend', { className: hideLegend ? 'ops-sr-only' : 'ops-label' }, 'Roles'), options);
    return { node: fieldset, value: () => inputs.filter((i) => i.checked).map((i) => i.value) };
  };

  // "All branches" plus a checkbox per branch. Only branches the signed-in person can see
  // are offered; "All branches" only if they have it themselves.
  const branchPicker = ({ allBranches, ids }, idPrefix) => {
    const all = el('input', { type: 'checkbox', id: `${idPrefix}-all`, checked: !!allBranches, disabled: !myAllBranches });
    const boxes = branchList.map((b) =>
      el('input', { type: 'checkbox', id: `${idPrefix}-${b.id}`, value: b.id, checked: (ids || []).includes(b.id) })
    );
    const sync = () => boxes.forEach((box) => { box.disabled = all.checked; });
    all.addEventListener('change', sync);
    sync();
    const option = (input, label, desc, locked) =>
      el(
        'label',
        { className: locked ? 'ops-role-option is-locked' : 'ops-role-option', for: input.id },
        input,
        el('span', { className: 'ops-role-name' }, label),
        desc ? el('span', { className: 'ops-role-desc' }, desc) : null
      );
    const node = el(
      'fieldset',
      { className: 'ops-role-list' },
      el('legend', { className: 'ops-label' }, 'Branches'),
      option(all, 'All branches', myAllBranches ? 'Includes branches added later.' : 'Only someone with every branch can grant this.', !myAllBranches),
      branchList.map((b, i) => option(boxes[i], b.name, [b.isHeadOffice ? 'Head office' : null, b.isActive ? null : 'Inactive', b.location].filter(Boolean).join(' · '), false))
    );
    return {
      node,
      value: () => ({ allBranches: all.checked, branchIds: all.checked ? [] : boxes.filter((b) => b.checked).map((b) => b.value) }),
    };
  };

  const busy = (button, text) => {
    const original = button.textContent;
    button.disabled = true;
    button.textContent = text;
    return () => {
      button.disabled = false;
      button.textContent = original;
    };
  };

  const copyable = (url, id) => {
    const input = el('input', { className: 'ops-input', id, value: url, readonly: 'readonly', 'aria-label': 'One-time link' });
    const status = el('p', { className: 'ops-hint ops-status', 'aria-live': 'polite' });
    const copy = el(
      'button',
      {
        type: 'button',
        className: 'ops-btn',
        on: {
          click: async () => {
            try {
              await navigator.clipboard.writeText(url);
              status.textContent = 'Link copied.';
            } catch (err) {
              input.select();
              status.textContent = 'Select the link and copy it.';
            }
          },
        },
      },
      'Copy link'
    );
    input.addEventListener('focus', () => input.select());
    return el('div', { className: 'ops-field' }, el('div', { className: 'ops-link-box' }, input, copy), status);
  };

  // Shows a one-time set-password link. The server never shows it again.
  const showLink = ({ title, who, url, expiresAt, purpose }) => {
    const d = openDialog({ title });
    d.body.append(
      el(
        'p',
        { className: 'ops-subtitle' },
        purpose === 'invite'
          ? `Send this link to ${who} so they can choose a password and sign in.`
          : `Send this link to ${who} so they can choose a new password. Their current sessions end when they use it.`
      ),
      copyable(url, 'oneTimeLink'),
      el(
        'div',
        { className: 'ops-callout' },
        el('p', {}, `Works once, until ${when(expiresAt)}. It will not be shown again. Share it privately, not in a group chat.`)
      )
    );
    d.foot.append(el('button', { type: 'button', className: 'ops-btn ops-btn-primary', on: { click: d.close } }, 'Done'));
  };

  // --- Add staff -------------------------------------------------------------------

  const openCreate = () => {
    const d = openDialog({ title: 'Add staff member' });
    const username = el('input', { className: 'ops-input', id: 'newUsername', autocomplete: 'off', spellcheck: 'false', maxLength: 40 });
    const name = el('input', { className: 'ops-input', id: 'newName', autocomplete: 'off', maxLength: 120 });
    const email = el('input', { className: 'ops-input', id: 'newEmail', type: 'email', autocomplete: 'off', inputmode: 'email', maxLength: 200 });
    const picker = rolePicker([], 'newRole');
    const canAssignBranches = can('branches.assign_staff') && branchList.length > 0;
    const headOffice = branchList.find((b) => b.isHeadOffice);
    const branches = canAssignBranches ? branchPicker({ allBranches: false, ids: headOffice ? [headOffice.id] : [] }, 'newBranch') : null;
    const error = el('p', { className: 'ops-error', role: 'alert' });
    const save = el('button', { type: 'submit', className: 'ops-btn ops-btn-primary' }, 'Add and create invite link');

    const form = el(
      'form',
      { className: 'ops-dialog-body', on: { submit: (e) => submit(e) } },
      field('newUsername', 'Username', username, '3 to 40 letters, numbers, dots, dashes or underscores. Used to sign in.'),
      field('newName', 'Full name', name),
      field('newEmail', 'Email (optional)', email),
      picker.node,
      branches ? branches.node : null,
      branches ? el('p', { className: 'ops-hint' }, 'Owners always see every branch.') : null,
      error
    );
    d.body.replaceWith(form);
    d.foot.append(el('button', { type: 'button', className: 'ops-btn', on: { click: d.close } }, 'Cancel'), save);
    save.setAttribute('form', 'createStaffForm');
    form.setAttribute('id', 'createStaffForm');
    username.focus();

    const submit = async (e) => {
      e.preventDefault();
      error.textContent = '';
      const roles = picker.value();
      if (!/^[a-zA-Z0-9._-]{3,40}$/.test(username.value.trim())) {
        error.textContent = 'Username must be 3 to 40 letters, numbers, dots, dashes or underscores.';
        username.focus();
        return;
      }
      if (!roles.length) {
        error.textContent = 'Choose at least one role.';
        return;
      }
      const done = busy(save, 'Adding...');
      try {
        const result = await api.post('/staff', {
          username: username.value.trim(),
          name: name.value.trim() || undefined,
          email: email.value.trim() || undefined,
          roles,
          ...(branches ? branches.value() : {}),
        });
        d.close();
        showLink({ title: 'Invite link', who: result.staff.name || result.staff.username, url: result.inviteUrl, expiresAt: result.inviteExpiresAt, purpose: 'invite' });
        load();
      } catch (err) {
        error.textContent = errorText(err);
        done();
      }
    };
  };

  // --- Staff detail --------------------------------------------------------------

  const openDetail = async (id) => {
    const d = openDialog({ title: 'Staff member', wide: true });
    d.body.append(el('p', { className: 'ops-hint' }, 'Loading...'));
    let staff;
    try {
      staff = await api.get(`/staff/${encodeURIComponent(id)}`);
    } catch (err) {
      d.body.replaceChildren(el('p', { className: 'ops-error', role: 'alert' }, errorText(err)));
      return;
    }
    renderDetail(d, staff);
  };

  const renderDetail = (d, staff) => {
    const isSelf = staff.id === myId();
    const manageable = isSelf || canManage(staff);
    d.dialog.querySelector('h2').textContent = staff.name || staff.username;

    const sections = [];

    sections.push(
      el(
        'section',
        { className: 'ops-section' },
        el(
          'dl',
          { className: 'ops-facts' },
          el('dt', {}, 'Username'),
          el('dd', {}, staff.username),
          el('dt', {}, 'Email'),
          el('dd', {}, staff.email || 'Not set'),
          el('dt', {}, 'Status'),
          el('dd', {}, statusBadge(staff.status)),
          el('dt', {}, 'Roles'),
          el('dd', {}, el('div', { className: 'ops-roles' }, staff.roles.map((r) => el('span', { className: 'ops-badge' }, roleName(r))))),
          el('dt', {}, 'Branches'),
          el('dd', {}, branchSummary(staff)),
          el('dt', {}, 'Last sign-in'),
          el('dd', { className: 'ops-num' }, timeEl(staff.lastLoginAt, 'Never')),
          el('dt', {}, 'Added'),
          el('dd', { className: 'ops-num' }, timeEl(staff.createdAt, 'Unknown')),
          staff.disabledAt ? el('dt', {}, 'Disabled') : null,
          staff.disabledAt ? el('dd', { className: 'ops-num' }, timeEl(staff.disabledAt)) : null
        )
      )
    );

    if (!manageable) {
      sections.push(
        el('div', { className: 'ops-callout' }, el('p', {}, 'This person has access you do not hold, so only someone with at least their access can change this account.'))
      );
    }

    // Details
    if (can('staff.edit') && manageable) {
      const name = el('input', { className: 'ops-input', id: 'editName', value: staff.name || '', maxLength: 120 });
      const email = el('input', { className: 'ops-input', id: 'editEmail', type: 'email', inputmode: 'email', value: staff.email || '', maxLength: 200 });
      const error = el('p', { className: 'ops-error', role: 'alert' });
      const save = el('button', { type: 'submit', className: 'ops-btn' }, 'Save details');
      sections.push(
        el(
          'form',
          {
            className: 'ops-section',
            on: {
              submit: async (e) => {
                e.preventDefault();
                error.textContent = '';
                const done = busy(save, 'Saving...');
                try {
                  const updated = await api.patch(`/staff/${staff.id}`, { name: name.value.trim() || null, email: email.value.trim() || null });
                  refreshDetail(d, updated.id);
                  load();
                } catch (err) {
                  error.textContent = errorText(err);
                  done();
                }
              },
            },
          },
          el('h3', {}, 'Details'),
          el('div', { className: 'ops-stack' }, field('editName', 'Full name', name), field('editEmail', 'Email', email), error, el('div', {}, save))
        )
      );
    }

    // Roles
    if (can('staff.roles.assign') && !isSelf && manageable && staff.status !== 'disabled') {
      const picker = rolePicker(staff.roles, 'editRole', { hideLegend: true });
      const error = el('p', { className: 'ops-error', role: 'alert' });
      const save = el('button', { type: 'submit', className: 'ops-btn' }, 'Save roles');
      sections.push(
        el(
          'form',
          {
            className: 'ops-section',
            on: {
              submit: async (e) => {
                e.preventDefault();
                error.textContent = '';
                const roles = picker.value();
                if (!roles.length) {
                  error.textContent = 'Choose at least one role.';
                  return;
                }
                const done = busy(save, 'Saving...');
                try {
                  await api.put(`/staff/${staff.id}/roles`, { roles });
                  refreshDetail(d, staff.id);
                  load();
                } catch (err) {
                  error.textContent = errorText(err);
                  done();
                }
              },
            },
          },
          el('h3', {}, 'Roles'),
          el('p', { className: 'ops-hint' }, 'Changes apply on their next request. Their current session stays signed in.'),
          picker.node,
          error,
          el('div', {}, save)
        )
      );
    } else if (isSelf) {
      sections.push(el('p', { className: 'ops-hint' }, 'You cannot change your own roles or disable your own account. Ask another owner.'));
    }

    // Branches
    if (can('branches.assign_staff') && !isSelf && manageable && !isOwnerAccount(staff) && staff.status !== 'disabled' && branchList.length) {
      const picker = branchPicker({ allBranches: staff.allBranches, ids: staff.assignedBranches }, 'editBranch');
      picker.node.querySelector('legend').className = 'ops-sr-only';
      const error = el('p', { className: 'ops-error', role: 'alert' });
      const save = el('button', { type: 'submit', className: 'ops-btn' }, 'Save branches');
      sections.push(
        el(
          'form',
          {
            className: 'ops-section',
            on: {
              submit: async (e) => {
                e.preventDefault();
                error.textContent = '';
                const done = busy(save, 'Saving...');
                try {
                  await api.put(`/staff/${staff.id}/branches`, picker.value());
                  refreshDetail(d, staff.id);
                  load();
                } catch (err) {
                  error.textContent = errorText(err);
                  done();
                }
              },
            },
          },
          el('h3', {}, 'Branches'),
          el('p', { className: 'ops-hint' }, 'They only see products and orders in these branches. Applies on their next request.'),
          picker.node,
          error,
          el('div', {}, save)
        )
      );
    }

    // Access and password
    const actions = [];
    const actionError = el('p', { className: 'ops-error', role: 'alert' });

    if (can('staff.password.reset') && manageable && staff.status !== 'disabled') {
      const invite = staff.status === 'pending_invitation';
      const button = el('button', { type: 'button', className: 'ops-btn' }, invite ? 'Create new invite link' : 'Create password reset link');
      button.addEventListener('click', async () => {
        actionError.textContent = '';
        const done = busy(button, 'Creating...');
        try {
          const result = await api.post(`/staff/${staff.id}/password-reset`, {});
          d.close();
          showLink({
            title: result.purpose === 'invite' ? 'Invite link' : 'Password reset link',
            who: staff.name || staff.username,
            url: result.url,
            expiresAt: result.expiresAt,
            purpose: result.purpose,
          });
        } catch (err) {
          actionError.textContent = errorText(err);
          done();
        }
      });
      actions.push(button);
    }

    if (can('staff.disable') && !isSelf && manageable) {
      if (staff.status === 'disabled') {
        const button = el('button', { type: 'button', className: 'ops-btn' }, 'Reactivate');
        button.addEventListener('click', async () => {
          actionError.textContent = '';
          const done = busy(button, 'Reactivating...');
          try {
            await api.post(`/staff/${staff.id}/enable`, {});
            refreshDetail(d, staff.id);
            load();
          } catch (err) {
            actionError.textContent = errorText(err);
            done();
          }
        });
        actions.push(button);
      } else {
        const button = el('button', { type: 'button', className: 'ops-btn ops-btn-danger' }, 'Disable account');
        button.addEventListener('click', () => confirmDisable(staff, () => {
          refreshDetail(d, staff.id);
          load();
        }));
        actions.push(button);
      }
    }

    if (actions.length) {
      sections.push(
        el(
          'section',
          { className: 'ops-section' },
          el('h3', {}, 'Access'),
          el('div', { className: 'ops-actions' }, actions),
          actionError
        )
      );
    }

    // Activity
    if (Array.isArray(staff.activity)) {
      sections.push(
        el(
          'section',
          { className: 'ops-section' },
          el('h3', {}, 'Recent activity'),
          staff.activity.length
            ? el(
                'ul',
                { className: 'ops-activity' },
                staff.activity.slice(0, 20).map((a) =>
                  el(
                    'li',
                    {},
                    el('span', {}, a.actorUsername && a.actorUsername !== staff.username ? `${actionLabel(a.action)} by ${a.actorUsername}` : actionLabel(a.action)),
                    timeEl(a.timestamp)
                  )
                )
              )
            : el('p', { className: 'ops-hint' }, 'No activity recorded yet.'),
          can('audit.view')
            ? el('p', { className: 'ops-hint' }, el('a', { href: `audit.html?actor=${encodeURIComponent(staff.id)}` }, 'See everything this person did in the activity log'))
            : null
        )
      );
    }

    d.body.replaceChildren(...sections);
    d.foot.replaceChildren(el('button', { type: 'button', className: 'ops-btn', on: { click: d.close } }, 'Close'));
  };

  const refreshDetail = async (d, id) => {
    try {
      renderDetail(d, await api.get(`/staff/${encodeURIComponent(id)}`));
    } catch (err) {
      d.body.replaceChildren(el('p', { className: 'ops-error', role: 'alert' }, errorText(err)));
    }
  };

  const confirmDisable = (staff, onDone) => {
    const d = openDialog({ title: `Disable ${staff.name || staff.username}?` });
    const reason = el('textarea', { className: 'ops-input', id: 'disableReason', rows: '3', maxLength: 500 });
    const error = el('p', { className: 'ops-error', role: 'alert' });
    d.body.append(
      el('p', {}, 'They are signed out everywhere straight away and cannot sign in until someone reactivates the account. Nothing they did is deleted.'),
      field('disableReason', 'Reason (recorded in the activity log)', reason),
      error
    );
    const confirm = el('button', { type: 'button', className: 'ops-btn ops-btn-danger' }, 'Disable account');
    confirm.addEventListener('click', async () => {
      error.textContent = '';
      const done = busy(confirm, 'Disabling...');
      try {
        await api.post(`/staff/${staff.id}/disable`, { reason: reason.value.trim() || undefined });
        d.close();
        onDone();
      } catch (err) {
        error.textContent = errorText(err);
        done();
      }
    });
    d.foot.append(el('button', { type: 'button', className: 'ops-btn', on: { click: d.close } }, 'Cancel'), confirm);
  };

  // --- Start -----------------------------------------------------------------------

  const start = async () => {
    try {
      const data = await api.get('/roles');
      roleInfo = { roles: data.roles, byKey: new Map(data.roles.map((r) => [r.key, r])) };
      for (const r of data.roles) roleSelect.appendChild(el('option', { value: r.key }, r.name));
    } catch (err) {
      // Role names fall back to their keys; the list still loads.
    }
    if (can('branches.view')) {
      try {
        const data = await api.get('/branches');
        branchList = data.items;
        myAllBranches = !!data.allBranches;
      } catch (err) {
        // Branch names then show as unknown; assigning is hidden.
      }
    }
    load();
  };

  start();
})();
