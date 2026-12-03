# shop.ai.co.zw deployment

The SuperApp backend and admin panel on the Afri Com server (`ssh tanaka@41.57.65.24`), replacing Render.

| Path | What |
|---|---|
| `https://shop.ai.co.zw/api/…` | Backend (Node, pm2 `superapp-api`, `127.0.0.1:5000`) |
| `https://shop.ai.co.zw/uploads/…` | Images uploaded through the admin panel |
| `https://shop.ai.co.zw/` | Admin panel (static files) |

On the server everything lives in `~/superapp`: `backend/`, `admin-panel/`, `deploy/` (these files), and `DEPLOYED_COMMIT`.

## First install

1. DNS: `shop.ai.co.zw` A record → `41.57.65.24` (done 2026-12-03).
2. Code: `git archive` of `backend` (without tests) and `admin-panel`, then `npm ci --omit=dev` in `backend/`.
3. Settings: `~/superapp/backend/.env` (mode 600). Copy every value from Render → Environment into it. `JWT_SECRET` and `KYC_ENCRYPTION_KEY` must be exactly Render's, or signed-in app users are logged out and stored KYC documents can't be decrypted. Keep the values already filled in (`HOST`, `PORT`, `TRUST_PROXY`, the Paynow URLs, `KYC_STORAGE_DIR`, the two `*_JOB_ENABLED=false`).
4. Start: `pm2 start ~/superapp/deploy/ecosystem.config.js && pm2 save`
5. nginx and HTTPS: `sudo bash ~/superapp/deploy/install-nginx.sh`

## While Render is still running

App versions before the switch still call `superapp-diht.onrender.com`. Both backends use the same MongoDB Atlas database, so only one may run the background jobs: Render keeps them, and this server has `KYC_JOB_ENABLED=false` and `PAYMENT_JOB_ENABLED=false`. When Render is shut down, set both to `true` here and run `pm2 restart superapp-api`.

KYC files uploaded through Render stay on Render's disk (and are lost when it restarts). Files uploaded here are stored in `~/superapp/backend/kyc_storage`.

## Update the code

From the repo root on a dev machine:

```bash
git archive --format=tar HEAD backend admin-panel ':!backend/tests' \
  | ssh tanaka@41.57.65.24 'tar -x -C ~/superapp && cd ~/superapp/backend && npm ci --omit=dev && pm2 restart superapp-api'
```

The archive never contains `.env`, `uploads/` or `kyc_storage/`, so they are kept.

## Check

```bash
curl -sI https://shop.ai.co.zw/                    # 200, admin panel
curl -s  https://shop.ai.co.zw/api/products | head -c 200
curl -s -o /dev/null -w '%{http_code}\n' https://shop.ai.co.zw/api/admin/kyc/settings   # 401: no token
pm2 logs superapp-api --lines 50
```
