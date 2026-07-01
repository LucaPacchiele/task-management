# Task Management Queue

Mobile-first React + Vite + Supabase app for managing a live queue of tasks.
No login required — each booking is protected by a short, memorable
`edit_token` (e.g. `GIU-TES-A7K`) that the user must save to edit or delete
their entry. An optional `/admin` page (password-protected) lets a moderator
reorder, call next, mark done, hide or delete entries.

## Features

- Mobile first, beach-sunset palette, large touch targets, focus styles.
- Book a task: name, description, "I'm looking for a collaborator",
  "I'm available to collaborate".
- Live queue (`ORA IN CODA`) with realtime updates via Supabase.
- "Cerco un collaboratore" section listing only entries that want help.
- Fixed bottom bar with the live count of people available to collaborate.
- Modal after booking that shows the memorable code and asks the user
  to save it.
- Edit/Delete page that accepts the code and shows codes saved on the
  current device (localStorage).
- Admin dashboard (`/admin`) protected by a configurable password with:
  - call next, mark `current` / `done` / `hidden` / `waiting`,
  - move up/down, delete,
  - toggle the visibility of hidden entries.

## Stack

- React 18, React Router (Hash routing for GH Pages), Vite 5.
- `@supabase/supabase-js` v2 (Realtime Postgres changes).

## Project structure

```
.
├── index.html
├── package.json
├── vite.config.js
├── .env.example
├── .github/workflows/deploy.yml      # GitHub Pages CI
├── supabase/
│   └── schema.sql                    # Tables, RLS, RPCs, realtime
└── src/
    ├── main.jsx
    ├── App.jsx
    ├── index.css
    ├── supabaseClient.js
    ├── hooks/useQueue.js
    ├── utils/codeGenerator.js
    └── pages/
        ├── Home.jsx
        ├── EditBooking.jsx
        └── Admin.jsx
```

## Setup (local)

1. **Install dependencies**

   ```bash
   npm install
   ```

2. **Create the Supabase project** at <https://supabase.com> and copy
   the project URL and the **anon** key from `Project settings → API`.

3. **Run the SQL** in `supabase/schema.sql` in the Supabase SQL editor.
   Before running, **change** the admin password constant inside the
   `check_admin` function (line `if p_pwd ... <> 'changeme'`).

4. **Create `.env`** from the template and fill it in:

   ```bash
   cp .env.example .env
   ```

   ```
   VITE_SUPABASE_URL=https://YOUR-PROJECT.supabase.co
   VITE_SUPABASE_ANON_KEY=eyJ...
   VITE_ADMIN_PASSWORD=changeme            # MUST match the SQL constant
   VITE_BASE=/                             # leave as / for local dev
   ```

5. **Start it**

   ```bash
   npm run dev
   ```

   Open <http://localhost:5173>.

## Deploy to GitHub Pages

Two options:

### A) GitHub Actions (recommended)

1. Push the repo to GitHub.
2. In the repo, go to **Settings → Pages** and set
   **Source = GitHub Actions**.
3. In **Settings → Secrets and variables → Actions**, add:
   - `VITE_SUPABASE_URL`
   - `VITE_SUPABASE_ANON_KEY`
   - `VITE_ADMIN_PASSWORD`
4. Push to `main`. The workflow in `.github/workflows/deploy.yml`
   builds with `VITE_BASE=/<repo-name>/` and publishes `dist/`.

The app uses **HashRouter** so GitHub Pages (which doesn't do SPA
fallback) serves every route correctly.

### B) Manual via `gh-pages`

```bash
# .env must already contain VITE_BASE=/<repo-name>/
npm run build
npx gh-pages -d dist
```

Then enable Pages from the `gh-pages` branch in repo settings.

## Security notes

This app is intentionally **low-assurance** — there is no real auth.

- The Supabase **anon** key is safe to ship in the bundle. RLS policies
  in `schema.sql` make sure that, with that key alone, a visitor can
  only `SELECT` (non-hidden rows) and `INSERT`.
- `UPDATE` and `DELETE` are **denied** by RLS. They go through
  `user_update_entry` / `user_delete_entry` RPCs, which require the
  caller to know the row's `edit_token`.
- Admin operations go through `admin_*` RPCs that take the password as
  an argument and compare it server-side in `check_admin`. The same
  password is also checked client-side just to gate the UI. **Anyone
  who guesses the password can act as admin.** For production replace
  this with Supabase Auth + an `admins` table + RLS by `auth.uid()`.
- Input length is bounded both in the React form and via Postgres
  `CHECK` constraints.

## Useful commands

```bash
npm run dev        # local dev server
npm run build      # production bundle into dist/
npm run preview    # serve the production bundle locally
npm run deploy     # gh-pages -d dist  (manual deploy)
```
