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
        const title = document.createElement('h3');
        title.textContent = product.name + (product.isAvailable ? '' : ' (Hidden)');
        const prices = document.createElement('p');
        prices.textContent = `$${product.price}`;
        if (product.discountPrice) {
            const was = document.createElement('span');
            was.style.cssText = 'text-decoration: line-through; color: #64748b; margin-left: 6px;';
            was.textContent = `$${product.discountPrice}`;
            prices.appendChild(was);
        }
        prices.appendChild(document.createTextNode(` - Stock: ${product.stock}`));
        const meta = document.createElement('p');
        meta.textContent = [product.category || 'No category', product.branchName].filter(Boolean).join(' · ');
        info.append(title, prices, meta);

        const actions = document.createElement('div');
        if (Session.can('products.edit')) {
            const edit = document.createElement('button');
            edit.className = 'btn-edit';
            edit.textContent = 'Edit';
            edit.addEventListener('click', () => populateEditForm(product._id));
            actions.appendChild(edit);
        }
        if (Session.can('products.delete')) {
            const del = document.createElement('button');
            del.className = 'delete-btn';
            del.textContent = 'Delete';
            del.addEventListener('click', () => deleteProduct(product._id));
            actions.appendChild(del);
        }
        row.append(info, actions);
        productList.appendChild(row);
    });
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
productForm.addEventListener('submit', async (e) => {
    e.preventDefault();

    const productData = {
        name: document.getElementById('name').value,
        price: parseFloat(document.getElementById('price').value),
        category: document.getElementById('category').value,
        imageUrl: document.getElementById('imageUrl').value,
        description: document.getElementById('description').value,
        stock: parseInt(document.getElementById('stock').value),
        discountPrice: document.getElementById('discountPrice').value ? parseFloat(document.getElementById('discountPrice').value) : null,
        isAvailable: document.getElementById('isAvailable').checked,
        branchId: document.getElementById('branchId').value || undefined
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

        if (response.ok) {
            alert(editingProductId ? 'Product updated!' : 'Product added!');
            resetForm();
            fetchProducts();
        } else {
            const errorData = await response.json();
            alert('Error: ' + errorData.message);
        }
    } catch (error) {
        console.error('Error saving product:', error);
        alert('Failed to connect to server.');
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
    document.getElementById('discountPrice').value = product.discountPrice || '';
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
    submitBtn.textContent = 'Update Product';
    cancelEditBtn.style.display = 'inline-block';

    // Scroll to form
    window.scrollTo({ top: 0, behavior: 'smooth' });
};

cancelEditBtn.addEventListener('click', resetForm);

function resetForm() {
    productForm.reset();
    editingProductId = null;
    submitBtn.textContent = 'Add Product';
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

        if (response.ok) {
            fetchProducts();
        } else {
            alert('Error deleting product');
        }
    } catch (error) {
        console.error('Error deleting product:', error);
    }
};


// Populate Categories Dropdown
// Populate Categories Dropdown
async function loadCategories() {
    try {
        console.log('Fetching categories...');
        const response = await authFetch(CONFIG.API_URL + '/categories');
        // Note: Using full URL to avoid any relative path issues

        if (!response.ok) throw new Error('Failed to fetch categories');

        const categories = await response.json();
        console.log('Categories loaded:', categories);

        const select = document.getElementById('category');
        select.innerHTML = '<option value="">Select Category</option>';

        if (categories.length === 0) {
            console.warn('No categories found in database');
        }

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
    renderProducts(allProducts.filter(product =>
        (!branch || product.branchId === branch) &&
        (product.name.toLowerCase().includes(searchTerm) ||
            (product.category && product.category.toLowerCase().includes(searchTerm)))
    ));
}
document.getElementById('searchInput').addEventListener('input', applyFilters);
document.getElementById('branchFilter').addEventListener('change', applyFilters);

// Initial load
loadCategories();
fetchProducts();
