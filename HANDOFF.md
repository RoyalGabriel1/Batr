# BATR — Handoff & Backend Plan

**Status:** frontend-only demo. This document is the record of how to turn it into a
real, multi-user site. Read this first if you're picking the project back up.

Last updated: 2026-11-30

---

## 1. Where the project is now

- A React 19 + Vite + TypeScript + Tailwind 4 **single-page app**. No server.
- All state lives in the browser (`localStorage`, key `batr.store.v1`) inside
  [`src/lib/store.tsx`](../src/lib/store.tsx).
- "Sign in" is fake — it just flips a flag. There are no real accounts.
- Seed data (members, offers, threads) is hard-coded in
  [`src/lib/data.ts`](../src/lib/data.ts).
- Counterparts reply automatically (`AUTO_REPLIES`) to simulate a second person.
- Photos are static files in `public/img/`.

**Consequence:** nothing is shared between users or devices, and clearing the
browser wipes everything.

## 2. The goal

Make it behave like a normal website:

1. Real **sign-ups and sign-in** (email + password, and Google).
2. Data **stored on a server**, shared by all users, surviving refreshes and devices.
3. Real **photo uploads**.
4. Real **two-person conversations** (one user proposes, the other replies).
5. Deployed and reachable on a public URL.

**Out of scope for now:** payments, SMS, moderation tooling, native mobile apps.

## 3. The approach (decided)

Use **Supabase** for everything server-side, and keep the existing React UI.

- **Postgres** database (offers, threads, messages…)
- **Supabase Auth** (email/password + Google OAuth)
- **Supabase Storage** (offer photos)
- **Row Level Security (RLS)** so a user can only touch their own data
- **Realtime** so chat messages appear without a refresh

Why this works with almost no rework: the UI only ever talks to the store through
one interface — `StoreValue` in `src/lib/store.tsx`. We keep every page and
component and replace the store's *internals* with Supabase calls.

```
Pages / components  ──►  StoreValue interface  ──►  [ localStorage ]   ← today
                                                └─►  [ Supabase API  ]   ← target
```

## 4. Database schema

The full, runnable SQL is in [`supabase/schema.sql`](../supabase/schema.sql). It
creates the tables, enums, RLS policies, the storage bucket and realtime. Summary:

| Table            | Mirrors (current code) | Notes |
|------------------|------------------------|-------|
| `profiles`       | `Member`               | 1:1 with `auth.users`; auto-created on sign-up by a trigger |
| `offers`         | `Offer`                | `handover` is an enum array; `photos` is a text array of storage URLs |
| `threads`        | `Thread`               | Stores **both** participants (`owner_id`, `proposer_id`). `incoming` / `counterpartId` are derived from the signed-in user. |
| `revisions`      | `Revision`             | `unique(thread_id, n)` — revisions are forward-only |
| `messages`       | `Message`              | Realtime-enabled |
| `saved_offers`   | `savedIds`             | join table |
| `liked_offers`   | `likedIds`             | join table |

Design notes:

- **Unread counts** are computed from `threads.owner_last_read_at` /
  `proposer_last_read_at` instead of a stored integer — no trigger needed.
- **Offer visibility:** `status = 'active'` or you own it.
- **Thread visibility:** only the two participants.
- Photos are uploaded to the `offer-photos` bucket under `<user-id>/<offer-id>/…`.

## 5. What you (the owner) must do

Do these once. I can do the code side after step 6.

1. **Create a Supabase project** at <https://supabase.com> → New project.
   Pick the region closest to your users (for Nigeria: **EU (Frankfurt)** or
   **EU (Ireland)**), set a database password, wait for it to provision.
2. **Copy two values** from Project Settings → API:
   - `Project URL`
   - `anon public` key
   Send them to me, or paste them into `.env.local` yourself (see §6).
3. **Run the schema:** Supabase → SQL Editor → paste all of
   [`supabase/schema.sql`](../supabase/schema.sql) → Run.
4. **Turn on Auth providers:** Authentication → Providers
   - **Email**: enable. Decide whether "Confirm email" is on (recommended).
   - **Google**: enable, then paste a Google Cloud OAuth **Client ID** and
     **Secret**. In Google Cloud → Credentials, set the authorised redirect URI to
     `https://<your-project-ref>.supabase.co/auth/v1/callback`.
5. **Set Auth URLs:** Authentication → URL Configuration
   - Site URL: your live URL (e.g. `https://batr.vercel.app`)
   - Redirect URLs: add that plus `http://localhost:5173`
6. **Tell me the project is ready** (with the two values) and I'll wire the code.

## 6. Environment variables

Create `.env.local` in the project root (already git-ignored):

```
VITE_SUPABASE_URL=https://<project-ref>.supabase.co
VITE_SUPABASE_ANON_KEY=<anon-public-key>
```

The `anon` key is safe to ship in a browser **only because RLS is enabled** —
never put the `service_role` key in a `VITE_` variable.

For the live site, add the same two variables in your host's dashboard:

- **Vercel:** Project → Settings → Environment Variables
- **Netlify:** Site → Site configuration → Environment variables

`.env.example` (checked in) documents the names without the values.

## 7. Code changes (what I'll do after §5)

| File | Change |
|------|--------|
| `package.json` | add `@supabase/supabase-js` |
| `src/lib/supabase.ts` | **new** — create the client from the env vars |
| `src/lib/store.tsx` | rewrite internals: load from Supabase, write through on every action, subscribe to `supabase.auth.onAuthStateChange` |
| `src/pages/SignIn.tsx` | real `signUp` / `signInWithPassword` / `signInWithOAuth({ provider: 'google' })` |
| `src/pages/CreateOffer.tsx` | upload photos to Storage, then insert the `offers` row |
| `src/pages/Thread.tsx` | send messages via Supabase; subscribe to Realtime for the other party's replies |
| `src/App.tsx` | route guards — require a session for `/offers/new`, `/my-offers`, `/saved`, `/exchanges`, `/account` |
| `src/components/DemoBanner.tsx` | remove (no longer a demo), or repurpose as an "email not confirmed" notice |
| `src/lib/data.ts` | remove fake members / `AUTO_REPLIES` / `CURRENT_USER_ID`; keep optional demo seed |
| `.env.example` | **new** — documents the env var names |

`CURRENT_USER_ID` becomes the Supabase `auth.uid()`. The `resetDemo` action is
deleted. Auto-replies are deleted — a real counterpart replies now.

## 8. Deploy

- Front end: already configured for **Vercel** ([`vercel.json`](../vercel.json))
  and **Netlify** ([`netlify.toml`](../netlify.toml)). Either works.
- Add the two env vars in §6 to whichever host you use, then redeploy.
- Supabase is hosted for you — nothing to deploy there.

## 9. Verification checklist (after wiring)

- [ ] Sign up with a new email; the confirmation email arrives; `profiles` row appears.
- [ ] Sign in with Google from a clean browser.
- [ ] Publish an offer with a photo; the photo is in the `offer-photos` bucket.
- [ ] A second account can see that offer in Explore, but not edit it.
- [ ] Account A proposes to Account B's offer; see it in Exchanges.
- [ ] Account B sees it (and any message) **without a refresh** (realtime).
- [ ] Counters/accept flow updates the thread for both sides.
- [ ] Sign out, refresh — still signed out; data still present.
- [ ] Try to open another user's thread URL directly — blocked by RLS.

## 10. Decisions log

| Decision | Choice | Rationale |
|----------|--------|-----------|
| Backend | Supabase | One service for DB + auth + storage + realtime; minimal code; free tier |
| Sign-up methods | Email/password + Google | Broadest reach with one extra tap for Google |
| Design | Unchanged | UI is already matched to the client's preview |
| Data access | RLS, client-side SDK | No bespoke API server to build or maintain |
| Payments | Deferred | Not needed to launch; revisit after onboarding |

## 11. Where we stopped / next step

**Stopped at:** plan + record written. **No app code changed for the backend yet** —
the app still runs on `localStorage`.

**Next step:** you complete §5 (create the Supabase project, run the schema,
enable Email + Google). Then hand me the `Project URL` and `anon` key and I'll do
all of §7, verify with §9, and push.

**Known follow-ups (later):**
- Email deliverability: add custom SMTP (e.g. Resend) + a verified sending domain
  before public launch; the default Supabase mailer is rate-limited.
- Abuse/reporting tools, and a way to pause/suspend accounts.
- Free-tier limits (DB size, storage, monthly active users) — revisit at scale.
