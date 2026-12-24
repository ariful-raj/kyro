# Kyro – Telegram Mini App + standalone Admin (Supabase + Vercel)

```
kyro/   (repo ariful-raj/kyro)
├─ schema.sql                  fresh-install SQL (paste once in the Supabase SQL Editor)
├─ functions/kyro/index.ts     Edge Function: user API, admin API, S2S ad postback
├─ miniapp/   index.html  env.js  vercel.json     → Vercel project 1 (app.<domain>), no admin code
├─ admin/     index.html  env.js  vercel.json     → Vercel project 2 (admin.<domain>)
├─ README.md
└─ .gitignore
```

## 1. Push to GitHub (ariful-raj/kyro)
```bash
cd kyro
git init -b main                      # skip if it is already a clone
git remote add origin https://github.com/ariful-raj/kyro.git || git remote set-url origin https://github.com/ariful-raj/kyro.git
git add .
git commit -m "Network diagnostics, live admin (Realtime), idempotent schema"
git push -u origin main               # add --force-with-lease only if you intend to overwrite the remote
```

## 2. Supabase
1. SQL Editor → paste all of `schema.sql` → Run. It is **idempotent** (safe to re-run; no 42P07 / 42723). If an old broken install keeps failing, reset first: `drop schema public cascade; create schema public; grant usage on schema public to anon,authenticated,service_role;` (this deletes data), then run `schema.sql`.
2. Authentication → Users → create your admin (email + password). Sign-in is email + password only: use a long unique password and turn OFF public sign-ups (Authentication > Providers > Email).
3. `insert into admin_roles(user_id) select id from auth.users where email='you@example.com';`
4. Admin → Withdraw: add methods (or SQL: `insert into withdraw_methods(id,name,min,max) values('usdt','USDT (TRC20/TON)',5,500);`).

## 3. Edge Function secrets + deploy
```bash
supabase init && mkdir -p supabase/functions && cp -r functions/kyro supabase/functions/
supabase link --project-ref <ref>
supabase secrets set BOT_TOKEN=<BotFather token> \
  APP_JWT_SECRET=<Project Settings > API > JWT Secret> \
  APP_ORIGIN=https://app.example.com ADMIN_ORIGIN=https://admin.example.com \
  AD_POSTBACK_SECRET=$(openssl rand -hex 32)
supabase functions deploy kyro --no-verify-jwt
```
Required secrets: `BOT_TOKEN`, `APP_JWT_SECRET`, `APP_ORIGIN`, `ADMIN_ORIGIN`, `AD_POSTBACK_SECRET`. `service_role` is injected server-side; **never** put it in `env.js`.
Admin endpoints (all need a signed-in admin: valid token + `admin_roles` row): `POST /admin/points/adjust`, `POST /admin/users/ban`, `POST /admin/users`, `GET|POST /admin/ads/stats`, `POST /admin/ads/toggle` (the admin UI uses the equivalent `{"a":"adm_…"}` JSON body).

## 4. env.js (public values only)
`miniapp/env.js`: `URL`, `ANON`, `API` (`https://<ref>.supabase.co/functions/v1/kyro`), `BOT`, `APP`. `admin/env.js`: `URL`, `ANON`, `API`. Commit them after editing.

## 5. Vercel: import the SAME repo twice
1. Add New → Project → pick `kyro-supabase`. Name `kyro-app`. **Root Directory: `miniapp`**. Framework: Other, no build/output settings. Deploy. Settings → Domains → `app.example.com`.
2. Add New → Project → same repo again. Name `kyro-admin`. **Root Directory: `admin`**. Deploy. Domains → `admin.example.com`.
3. DNS: `app` CNAME `cname.vercel-dns.com` (apex: A `76.76.21.21`); `admin` CNAME `cname.vercel-dns.com`.
4. BotFather → your bot → Menu Button / `/newapp` → `https://app.example.com`.
Each folder's `vercel.json` already sets security headers (CSP, nosniff; admin: no-store, noindex, frame-ancestors none).

## 6. Protect admin (Cloudflare Access + IP guidance)
Proxy `admin` through Cloudflare (orange cloud, SSL Full), then Zero Trust → Access → Self-hosted app `admin.example.com` → Allow only your email/IP. The API is additionally gated by Supabase JWT + `admin_roles`.

## 7. Ads
Admin → Ads: IDs, reward, cooldown, daily cap, `s2s` or `timed` per network. S2S postback URL for each network dashboard:
`https://<ref>.supabase.co/functions/v1/kyro/ads/postback?net=<adsgram|monetag|richads>&token={session token macro}&event={unique event id macro}&secret=<AD_POSTBACK_SECRET>` (Adsgram may send `uid=[userId]` instead of `token`). `timed` only checks 15 s elapsed and can be gamed. Verify SDK calls against each network's current docs.

## 8. Troubleshooting "নেটওয়ার্ক ত্রুটি" (network error)
Open the Mini App URL with `?debug=1` (or `localStorage.kyro_debug="1"`) to see a diagnostics block: API URL, origin, health probe, last HTTP status/body.
| Symptom in diagnostics | Fix |
|---|---|
| `env.js still has placeholder…` | edit `miniapp/env.js` (`URL`, `ANON`, `API`, `BOT`), redeploy |
| `fetch failed … CORS` | `supabase secrets set APP_ORIGIN=https://<your app origin>` (exact origin, no path), redeploy the function; `/health` shows `allowed:false` until it matches |
| `HTTP 404 non-JSON` | function not deployed under the name `kyro` |
| `HTTP 401 non-JSON` | deploy with `--no-verify-jwt` |
| `E_AUTH` / `read failed … JWT` | `APP_JWT_SECRET` must be the project JWT secret; `BOT_TOKEN` must belong to the bot that opens the app |
| "Please open this app from Telegram" | you opened the URL in a normal browser (no `initData`) |
| `E_GENERIC` / "Server error" on admin | `supabase secrets set ADMIN_DEBUG=1`, redeploy, sign in again: the real database/auth message is shown after "—". **Unset it afterwards** (`supabase secrets unset ADMIN_DEBUG`). If it says `Invalid API key` / permission denied for the service client, create a Secret key (Settings > API Keys) and `supabase secrets set SB_SECRET_KEY=sb_secret_...` |
