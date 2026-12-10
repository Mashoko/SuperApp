const API_URL = CONFIG.API_URL + '/products';
const token = localStorage.getItem('token');

if (!token) {
    window.location.href = 'login.html';
}

const productForm = document.getElementById('productForm');
const productList = document.getElementById('productList');
let editingProductId = null;
const submitBtn = document.getElementById('submitBtn');
const cancelEditBtn = document.getElementById('cancelEdit');

// Logout function
// Logout function is globally defined in index.html

// Helper for authenticated fetch
async function authFetch(url, options = {}) {
    const headers = {
        ...options.headers,
        'Authorization': `Bearer ${token}`
    };

    const response = await fetch(url, { ...options, headers });

    if (response.status === 401) {
        logout();
        return null;
    }

    return response;
}

// Fetch and display products
// function fetchProducts defined below due to hoisting preference or re-definition
// We will replace the original function completely.

const { el } = window.Ops;
const STATUS_BADGE = {
    draft: ['Draft', 'ops-badge-draft'],
    pending_review: ['Waiting for review', 'ops-badge-pending'],
    published: ['Published', 'ops-badge-active'],
    rejected: ['Rejected', 'ops-badge-rejected'],
};
const FIELD_LABELS = { unit: 'Sold by', name: 'Name', description: 'Description', price: 'Price', discountPrice: 'Discount price', stock: 'Stock', category: 'Category', imageUrl: 'Image', branchId: 'Branch' };
// "each" reads as "each"; anything else as "per kg", "per pack" and so on.
const unitText = (unit) => (unit === 'each' ? 'each' : `per ${unit}`);
const branchName = (id) => (myBranches.find(b => b.id === String(id)) || {}).name || 'Another branch';
const showValue = (key, value) => {
    if (value === null || value === undefined || value === '') return 'None';
    if (key === 'branchId') return branchName(value);
    if (key === 'unit') return unitText(value);
    if (key === 'imageUrl') return 'New image';
    if (key === 'price' || key === 'discountPrice') return `$${value}`;
    return String(value);
};

// The note under a product: why it was rejected, or what is waiting for review.
function reviewNote(product) {
    if (product.pendingChanges) {
        const list = el('ul', { className: 'review-changes' });
        Object.entries(product.pendingChanges).forEach(([key, value]) => {
            list.appendChild(el('li', {},
                `${FIELD_LABELS[key] || key}: `,
                el('span', { className: 'was' }, showValue(key, product[key])),
                ' to ',
                el('strong', {}, showValue(key, value))));
        });
        return el('div', { className: 'review-note' },
            el('p', {}, `Changes from ${product.pendingByName || 'a staff member'} are waiting for review. The app still shows the current version.`),
            list);
    }
    if (product.status === 'pending_review') {
        return el('div', { className: 'review-note' }, el('p', {}, `Sent for review by ${product.submittedByName || 'a staff member'}.`));
    }
    if (product.reviewNote) {
        const who = product.reviewedByName || 'An approver';
        return el('div', { className: 'review-note is-rejected' },
            el('p', {}, `${who} ${product.status === 'rejected' ? 'rejected this product' : 'rejected the last changes'}: `, el('strong', {}, product.reviewNote)));
    }
    return null;
}

// Buttons that move a product through review, depending on its state and who is looking.
function reviewButtons(product) {
    const buttons = [];
    const button = (label, onClick, kind = '') => el('button', { type: 'button', className: `ops-btn ${kind}`, on: { click: onClick } }, label);
    const waiting = product.status === 'pending_review' || product.pendingChanges;
    if (product.canReview) {
        buttons.push(button(product.pendingChanges ? 'Approve changes' : 'Approve', () => reviewAction(product, 'approve'), 'ops-btn-primary'));
        buttons.push(button('Reject', () => rejectDialog(product), 'ops-btn-danger'));
    }
    if (product.canWithdraw) buttons.push(button('Withdraw', () => reviewAction(product, 'withdraw')));
    if (!waiting && (product.status === 'draft' || product.status === 'rejected')) {
        if (Session.can('products.approve')) buttons.push(button('Publish', () => reviewAction(product, 'publish'), 'ops-btn-primary'));
        else if (Session.can('products.edit')) buttons.push(button('Submit for review', () => reviewAction(product, 'submit'), 'ops-btn-primary'));
    }
    return buttons;
}

// Render products to the list. Built with DOM nodes, so names and categories that staff
// typed are shown as text, never as HTML.
function renderProducts(products) {
    productList.replaceChildren();
    if (products.length === 0) {
        const empty = document.createElement('p');
        empty.textContent = allProducts.length ? 'No products match.' : 'No products yet.';
        productList.appendChild(empty);
        return;
    }
    products.forEach(product => {
        const row = document.createElement('div');
        row.className = 'product-item';

        const info = document.createElement('div');
        info.className = 'product-info';
        const [label, cls] = STATUS_BADGE[product.status] || STATUS_BADGE.published;
        const title = el('div', { className: 'product-title' },
            el('h3', {}, product.name),
            el('span', { className: `ops-badge ${cls}` }, label),
            product.pendingChanges ? el('span', { className: 'ops-badge ops-badge-pending' }, 'Changes waiting') : null,
            product.isAvailable ? null : el('span', { className: 'ops-badge' }, 'Hidden'));
        const prices = document.createElement('p');
        prices.textContent = `$${product.price}`;
        if (product.discountPrice) {
            const was = document.createElement('span');
            was.style.cssText = 'text-decoration: line-through; color: #64748b; margin-left: 6px;';
            was.textContent = `$${product.discountPrice}`;
            prices.appendChild(was);
        }
        prices.appendChild(document.createTextNode(`${product.unit ? ` ${unitText(product.unit)}` : ' (unit not set)'} - Stock: ${product.stock}`));
        const meta = document.createElement('p');
        meta.textContent = [product.category || 'No category', product.branchName].filter(Boolean).join(' · ');
        info.append(title, prices, meta);
        const note = reviewNote(product);
        if (note) info.appendChild(note);

        const actions = el('div', { className: 'product-actions' }, ...reviewButtons(product));
        if (Session.can('products.edit')) {
            actions.appendChild(el('button', { type: 'button', className: 'ops-btn', on: { click: () => populateEditForm(product._id) } }, 'Edit'));
        }
        if (Session.can('products.delete')) {
            actions.appendChild(el('button', { type: 'button', className: 'ops-btn ops-btn-danger', on: { click: () => deleteProduct(product._id) } }, 'Delete'));
        }
        row.append(info, actions);
        productList.appendChild(row);
    });
}

const formMessage = document.getElementById('formMessage');
function say(text, isError = false) {
    formMessage.textContent = text;
    formMessage.classList.toggle('is-error', isError);
}

async function postReview(product, what, body = {}) {
    const response = await authFetch(`${CONFIG.API_URL}/admin/products/${product._id}/${what}`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(body),
    });
    if (!response) return null;
    const data = await response.json().catch(() => ({}));
    if (!response.ok) throw new Error(data.message || 'Something went wrong. Try again.');
    return data;
}

const DONE = {
    approve: 'approved. The app shows it now.',
    publish: 'published. The app shows it now.',
    submit: 'sent for review.',
    withdraw: 'withdrawn from review.',
};
async function reviewAction(product, what) {
    try {
        await postReview(product, what);
        say(`${product.name} ${DONE[what]}`);
    } catch (err) {
        say(err.message, true);
    }
    fetchProducts();
}

// Rejecting needs a reason the author will see.
function rejectDialog(product) {
    const { body, foot, close } = Ops.openDialog({ title: product.pendingChanges ? `Reject changes to ${product.name}` : `Reject ${product.name}` });
    const reason = el('textarea', { id: 'rejectReason', className: 'review-reason', maxLength: 500 });
    const error = el('p', { className: 'ops-error', role: 'alert' });
    body.append(
        el('label', { for: 'rejectReason', className: 'ops-label' }, 'Reason (the author sees this)'),
        reason,
        el('p', { className: 'ops-hint' }, product.pendingChanges ? 'The live product stays as it is.' : 'The product goes back to its author to fix.'),
        error);
    const confirm = el('button', { type: 'button', className: 'ops-btn ops-btn-danger' }, 'Reject');
    confirm.addEventListener('click', async () => {
        if (!reason.value.trim()) {
            error.textContent = 'Give a reason so the author knows what to fix.';
            reason.focus();
            return;
        }
        confirm.disabled = true;
        try {
            await postReview(product, 'reject', { reason: reason.value.trim() });
            close();
            say(`${product.name}: ${product.pendingChanges ? 'changes' : 'product'} rejected.`);
            fetchProducts();
        } catch (err) {
            error.textContent = err.message;
            confirm.disabled = false;
        }
    });
    foot.append(el('button', { type: 'button', className: 'ops-btn', on: { click: close } }, 'Cancel'), confirm);
    reason.focus();
}

// Branches this person can use, from the admin product list.
let myBranches = [];
function fillBranchSelects(currentId) {
    const select = document.getElementById('branchId');
    const filter = document.getElementById('branchFilter');
    const chosen = currentId || select.value;
    select.replaceChildren();
    myBranches
        .filter(b => b.isActive || b.id === currentId)
        .forEach(b => {
            const option = document.createElement('option');
            option.value = b.id;
            option.textContent = b.isActive ? b.name : `${b.name} (inactive)`;
            select.appendChild(option);
        });
    if (chosen && [...select.options].some(o => o.value === chosen)) select.value = chosen;

    const filtered = filter.value;
    filter.replaceChildren(new Option('All my branches', ''));
    myBranches.forEach(b => filter.appendChild(new Option(b.name, b.id)));
    filter.value = filtered;
    // One branch: nothing to choose.
    filter.style.display = myBranches.length > 1 ? '' : 'none';
}

// Add new product
// Add or Update product
// What the main form button does: approvers publish, everyone else submits for review.
// "Save draft" keeps a new product private.
function setFormButtons() {
    const draftBtn = document.getElementById('draftBtn');
    if (editingProductId) {
        const product = allProducts.find(p => p._id === editingProductId) || {};
        const live = product.status === 'published';
        submitBtn.textContent = live && !Session.can('products.approve') ? 'Send changes for review' : 'Save changes';
        draftBtn.style.display = 'none';
    } else {
        submitBtn.textContent = Session.can('products.approve') ? 'Publish' : 'Submit for review';
        draftBtn.style.display = '';
    }
}
let saveAction = null;
document.getElementById('draftBtn').addEventListener('click', () => {
    if (!productForm.reportValidity()) return;
    saveAction = 'draft';
    productForm.requestSubmit();
});

productForm.addEventListener('submit', async (e) => {
    e.preventDefault();
    const action = editingProductId ? undefined : (saveAction || (Session.can('products.approve') ? 'publish' : 'submit'));
    saveAction = null;

    const productData = {
        name: document.getElementById('name').value,
        price: parseFloat(document.getElementById('price').value),
        category: document.getElementById('category').value,
        imageUrl: document.getElementById('imageUrl').value,
        description: document.getElementById('description').value,
        stock: parseInt(document.getElementById('stock').value),
        discountPrice: document.getElementById('discountPrice').value ? parseFloat(document.getElementById('discountPrice').value) : null,
        unit: document.getElementById('unit').value || undefined,
        isAvailable: Session.can('products.publish') ? document.getElementById('isAvailable').checked : undefined,
        branchId: document.getElementById('branchId').value || undefined,
        action
    };

    try {
        let response;
        if (editingProductId) {
            // Update existing
            response = await authFetch(`${API_URL}/${editingProductId}`, {
                method: 'PUT',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(productData)
            });
        } else {
            // Create new
            response = await authFetch(API_URL, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(productData)
            });
        }

        if (!response) return;
        const data = await response.json().catch(() => ({}));
        if (response.ok) {
            const name = productData.name;
            const message = response.status === 202 ? data.message
                : editingProductId ? `${name} saved.`
                : { draft: `${name} saved as a draft. Only staff can see it.`, submit: `${name} sent for review.`, publish: `${name} published. The app shows it now.` }[action];
            resetForm();
            say(message);
            fetchProducts();
        } else {
            say(data.message || 'Could not save the product.', true);
        }
    } catch (error) {
        say('Could not reach the server. Check your connection and try again.', true);
    }
});

// Edit Product Setup
window.populateEditForm = (id) => {
    // We need to fetch the single product or find it in the list.
    // simpler: assume we have the full list in memory or re-fetch.
    // For now, let's find it in the rendered DOM or just fetch it.
    // Ideally, pass the object, but stringifying in onclick is messy.
    // Let's just fetch all again or save 'products' globally?
    // Optimization: Save products globally.
};

// Re-write fetch to save global products
let allProducts = [];
async function fetchProducts() {
    try {
        const response = await authFetch(`${CONFIG.API_URL}/admin/products?limit=200`);
        if (!response) return;
        const data = await response.json();
        if (!response.ok) throw new Error(data.message || 'Could not load products');
        allProducts = data.products || [];
        myBranches = data.branches || [];
        fillBranchSelects(editingProductId ? (allProducts.find(p => p._id === editingProductId) || {}).branchId : null);
        applyFilters();
    } catch (error) {
        console.error('Error fetching products:', error);
        productList.innerHTML = '<p>Error loading products.</p>';
    }
}

window.populateEditForm = (id) => {
    const product = allProducts.find(p => p._id === id);
    if (!product) return;

    document.getElementById('name').value = product.name;
    document.getElementById('price').value = product.price;
    document.getElementById('category').value = product.category || '';
    document.getElementById('imageUrl').value = product.imageUrl || '';
    document.getElementById('description').value = product.description || '';

    // New fields
    document.getElementById('stock').value = product.stock || 0;
    // Stock only changes on the Inventory page once the product exists.
    document.getElementById('stock').readOnly = true;
    document.getElementById('stockLabel').textContent = 'In stock';
    document.getElementById('stockHint').textContent = 'Change stock on the Inventory page with Adjust stock, so every change has a reason.';
    document.getElementById('discountPrice').value = product.discountPrice || '';
    document.getElementById('unit').value = product.unit || '';
    document.getElementById('isAvailable').checked = product.isAvailable !== undefined ? product.isAvailable : true;
    fillBranchSelects(product.branchId);

    // Update Image Preview
    const previewBox = document.getElementById('previewBox');
    if (product.imageUrl) {
        const img = document.createElement('img');
        img.src = product.imageUrl;
        img.alt = '';
        img.onerror = () => { previewBox.textContent = 'Image not found'; };
        previewBox.replaceChildren(img);
    } else {
        previewBox.innerHTML = `<svg width="20" height="20" viewBox="0 0 24 24" fill="none" xmlns="http://www.w3.org/2000/svg"><path d="M21 19V5C21 3.9 20.1 3 19 3H5C3.9 3 3 3.9 3 5V19C3 20.1 3.9 21 5 21H19C20.1 21 21 20.1 21 19ZM8.5 13.5L11 16.51L14.5 12L19 18H5L8.5 13.5Z" fill="currentColor"/></svg>`;
    }

    editingProductId = id;
    setFormButtons();
    document.getElementById('formTitle').textContent = `Edit ${product.name}`;
    say(product.status === 'published' && !Session.can('products.approve')
        ? 'This product is live. Your changes go to an approver first; showing or hiding it applies at once.' : '');
    cancelEditBtn.style.display = 'inline-block';

    // Scroll to form
    window.scrollTo({ top: 0, behavior: 'smooth' });
};

cancelEditBtn.addEventListener('click', resetForm);

function resetForm() {
    productForm.reset();
    editingProductId = null;
    document.getElementById('stock').readOnly = false;
    document.getElementById('stockLabel').textContent = 'Opening stock';
    document.getElementById('stockHint').textContent = 'How many you have now. Later changes are made on the Inventory page.';
    setFormButtons();
    document.getElementById('formTitle').textContent = 'Add New Product';
    say('');
    cancelEditBtn.style.display = 'none';
    document.getElementById('imageUrl').value = '';
    document.getElementById('uploadStatus').textContent = 'No file selected';
    document.getElementById('previewBox').innerHTML = `<svg width="20" height="20" viewBox="0 0 24 24" fill="none" xmlns="http://www.w3.org/2000/svg"><path d="M21 19V5C21 3.9 20.1 3 19 3H5C3.9 3 3 3.9 3 5V19C3 20.1 3.9 21 5 21H19C20.1 21 21 20.1 21 19ZM8.5 13.5L11 16.51L14.5 12L19 18H5L8.5 13.5Z" fill="currentColor"/></svg>`;
}

// Delete product
window.deleteProduct = async (id) => {
    if (!confirm('Are you sure you want to delete this product?')) return;

    try {
        const response = await authFetch(`${API_URL}/${id}`, {
            method: 'DELETE'
        });

        if (!response) return;
        if (response.ok) {
            say('Product deleted.');
            fetchProducts();
        } else {
            const data = await response.json().catch(() => ({}));
            say(data.message || 'Could not delete the product.', true);
        }
    } catch (error) {
        say('Could not reach the server. Check your connection and try again.', true);
    }
};


// Populate Categories Dropdown
// Populate Categories Dropdown
async function loadCategories() {
    try {
        const response = await authFetch(CONFIG.API_URL + '/categories');
        // Note: Using full URL to avoid any relative path issues

        if (!response.ok) throw new Error('Failed to fetch categories');

        const categories = await response.json();

        const select = document.getElementById('category');
        select.innerHTML = '<option value="">Select Category</option>';


        categories.forEach(cat => {
            const option = document.createElement('option');
            option.value = cat.name;
            option.textContent = cat.name;
            select.appendChild(option);
        });
    } catch (e) {
        console.error('Failed to load categories', e);
        // alert('Failed to load categories: ' + e.message); // Optional: alert user
    }
}

// Search and branch filter
function applyFilters() {
    const searchTerm = document.getElementById('searchInput').value.toLowerCase();
    const branch = document.getElementById('branchFilter').value;
    const status = document.getElementById('statusFilter').value;
    const statusMatch = (p) => !status
        || (status === 'review' ? (p.status === 'pending_review' || !!p.pendingChanges) : p.status === status);
    const queue = allProducts.filter(p => p.status === 'pending_review' || p.pendingChanges).length;
    document.querySelector('#statusFilter option[value="review"]').textContent = queue ? `Needs review (${queue})` : 'Needs review';
    renderProducts(allProducts.filter(product =>
        statusMatch(product) &&
        (!branch || product.branchId === branch) &&
        (product.name.toLowerCase().includes(searchTerm) ||
            (product.category && product.category.toLowerCase().includes(searchTerm)))
    ));
}
document.getElementById('searchInput').addEventListener('input', applyFilters);
document.getElementById('branchFilter').addEventListener('change', applyFilters);
document.getElementById('statusFilter').addEventListener('change', applyFilters);

// Permissions can change after the page loads (Session.refresh), so redraw what depends on them.
document.addEventListener('session:refreshed', () => {
    setFormButtons();
    applyFilters();
});

// Initial load
setFormButtons();
loadCategories();
fetchProducts();
