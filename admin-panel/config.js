const CONFIG = {
    // API_URL: 'http://localhost:5000/api'
    API_URL: 'https://shop.ai.co.zw/api'
};

// Auto-detect local development
if (window.location.hostname === 'localhost' || window.location.hostname === '127.0.0.1' || window.location.protocol === 'file:') {
    CONFIG.API_URL = 'http://localhost:5000/api';
}

// Global Sidebar Toggle for Mobile
window.toggleSidebar = () => {
    const sidebar = document.querySelector('.sidebar');
    if (sidebar) {
        sidebar.classList.toggle('active');

        // Optional: Create overlay if not exists
        let overlay = document.querySelector('.sidebar-overlay');
        if (!overlay) {
            overlay = document.createElement('div');
            overlay.className = 'sidebar-overlay';
            overlay.style.cssText = 'position:fixed;top:0;left:0;right:0;bottom:0;background:rgba(0,0,0,0.3);z-index:99;display:none;backdrop-filter:blur(2px);';
            document.body.appendChild(overlay);
            overlay.addEventListener('click', window.toggleSidebar);
        }

        if (sidebar.classList.contains('active')) {
            overlay.style.display = 'block';
        } else {
            overlay.style.display = 'none';
        }
    }
};

// Signed-in staff member and their permissions. UI only: the server enforces every
// permission again. Must not throw when there is no stored user.
window.Session = (() => {
    const user = () => {
        try {
            const u = JSON.parse(localStorage.getItem('user'));
            return u && typeof u === 'object' ? u : null;
        } catch (err) {
            return null;
        }
    };
    const permissions = () => {
        const u = user();
        return new Set(u && Array.isArray(u.permissions) ? u.permissions : []);
    };
    const can = (perm) => permissions().has(perm);
    const canAny = (perms) => perms.some(can);

    // Pages in sidebar order, with the permission that makes each one useful.
    const PAGES = [
        ['orders.html', 'orders.view'],
        ['payments.html', 'payments.view'],
        ['index.html', 'products.view'],
        ['categories.html', 'categories.view'],
        ['branches.html', 'branches.view'],
        ['inventory.html', 'inventory.view'],
        ['banners.html', 'banners.view'],
        ['vouchers.html', 'vouchers.view'],
        ['faqs.html', 'faqs.view'],
        ['kyc.html', 'kyc.view'],
        ['staff.html', 'staff.view'],
        ['messages-reports.html', 'messaging.reports.view'],
        ['audit.html', 'audit.view'],
    ];
    const homePage = () => {
        const perms = permissions();
        const page = PAGES.find(([, perm]) => perms.has(perm));
        return page ? page[0] : 'index.html';
    };

    // Show or hide elements marked data-requires-permission="a b" (any of them).
    const applyVisibility = () => {
        const perms = permissions();
        document.querySelectorAll('[data-requires-permission]').forEach((node) => {
            const needed = (node.getAttribute('data-requires-permission') || '').split(/\s+/).filter(Boolean);
            node.hidden = !needed.some((p) => perms.has(p));
        });
    };

    // Refresh roles and permissions from the server, so a change made by the owner
    // shows up on the next page load. A 401 means the session was ended.
    const refresh = async () => {
        const token = localStorage.getItem('token');
        if (!token) return null;
        try {
            const res = await fetch(`${CONFIG.API_URL}/admin/me`, { headers: { Authorization: `Bearer ${token}` } });
            if (res.status === 401) {
                if (window.logout) window.logout();
                return null;
            }
            if (!res.ok) return null;
            const me = await res.json();
            localStorage.setItem('user', JSON.stringify(me));
            applyVisibility();
            document.dispatchEvent(new CustomEvent('session:refreshed', { detail: me }));
            return me;
        } catch (err) {
            return null;
        }
    };

    return { user, permissions, can, canAny, homePage, applyVisibility, refresh };
})();

(function initSession() {
    const start = () => {
        Session.applyVisibility();
        if (/login\.html$|set-password\.html$/.test(window.location.pathname)) return;
        const u = Session.user();
        // Sessions started before permissions existed: fetch them once, then reload so
        // the page renders with them.
        if (localStorage.getItem('token') && u && !Array.isArray(u.permissions)) {
            Session.refresh().then((me) => {
                if (me) window.location.reload();
            });
            return;
        }
        Session.refresh();
    };
    if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start);
    else start();
})();
