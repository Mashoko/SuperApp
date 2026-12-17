# shop.ai.co.zw deployment

The SuperApp backend and admin panel on the Afri Com server (`ssh tanaka@41.57.65.24`). Started fresh on 2026-12-03: Render and its MongoDB Atlas data are no longer used.

| Path | What |
|---|---|
| `https://shop.ai.co.zw/api/…` | Backend (Node, pm2 `superapp-api`, `127.0.0.1:5000`) |
| `https://shop.ai.co.zw/uploads/…` | Images uploaded through the admin panel |
| `https://shop.ai.co.zw/` | Admin panel (static files) |

On the server everything lives in `~/superapp`: `backend/`, `admin-panel/`, `deploy/` (these files), and `DEPLOYED_COMMIT`.

## First install

1. DNS: `shop.ai.co.zw` A record → `41.57.65.24` (done 2026-12-03).
2. Code: `git archive` of `backend` (without tests) and `admin-panel`, then `npm ci --omit=dev` in `backend/`.
3. Database: the server's own MongoDB 4.4 (`127.0.0.1:27017`, database `superapp`). It started empty.
4. Settings: `~/superapp/backend/.env` (mode 600). `JWT_SECRET`, `KYC_ENCRYPTION_KEY` and `ADMIN_PASSWORD` were generated on the server. **Back this file up somewhere safe:** without `KYC_ENCRYPTION_KEY` the stored KYC documents can never be read again. Paynow values were added by the owner.
5. First admin: `node scripts/create-super-admin.js` (username `admin`, password is `ADMIN_PASSWORD` in `.env`; read it on the server with `grep ADMIN_PASSWORD ~/superapp/backend/.env`).
6. Start: `pm2 start ~/superapp/deploy/ecosystem.config.js && pm2 save`
7. nginx and HTTPS: `sudo bash ~/superapp/deploy/install-nginx.sh`

## Background jobs

This is the only backend, so it runs the KYC reminder job and the payment expiry job (`KYC_JOB_ENABLED` and `PAYMENT_JOB_ENABLED` are left empty, which means on). Keep `instances: 1` in `ecosystem.config.js` so they never run twice.

## MongoDB access

The server's MongoDB has no login and listens only on `127.0.0.1`, shared with forex-website and ttryco. Any process on this server can read every database. Turning on authentication needs a user per app and a change to each app's connection string.

## Update the code

From the repo root on a dev machine:

```bash
git archive --format=tar HEAD backend admin-panel ':!backend/tests' \
  | ssh tanaka@41.57.65.24 'tar -x -C ~/superapp && cd ~/superapp/backend && npm ci --omit=dev && pm2 restart superapp-api'
```

The archive never contains `.env`, `uploads/` or `kyc_storage/`, so they are kept.

## Messages WebSocket

Messages uses a WebSocket at `wss://shop.ai.co.zw/ws/messaging` (added 2026-12-17). The live site file was edited by certbot, so `install-nginx.sh` does not replace it. Add the location once with:

```bash
sudo bash ~/superapp/deploy/add-messaging-ws.sh
```

It backs the site file up, inserts the block, and reloads nginx only if `nginx -t` passes. Live connections are tracked in memory, which is another reason to keep `instances: 1`.

## Check

```bash
curl -sI https://shop.ai.co.zw/                    # 200, admin panel
curl -s  https://shop.ai.co.zw/api/products | head -c 200
curl -s -o /dev/null -w '%{http_code}\n' https://shop.ai.co.zw/api/admin/kyc/settings   # 401: no token
pm2 logs superapp-api --lines 50
```
