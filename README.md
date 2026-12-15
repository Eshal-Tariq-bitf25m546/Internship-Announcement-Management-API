# Internship Announcement Management API

Backend for creating, publishing, filtering, updating and archiving internship announcements across tracks and batches.
Built on **Supabase** (Postgres + Auth + Row-Level Security) with a **Deno Edge Function** as the REST layer.

**Internship Track:** Backend Development with Supabase · **Author:** Eshal

---

## 1. Architecture

```
Client ──JWT──▶ Edge Function  /functions/v1/announcements
                 │  1. verify JWT (401)
                 │  2. role check via is_admin()  (403)
                 │  3. validate payload / query   (400 / 422)
                 ▼
            Postgres (RLS enforced with the caller's JWT)
```

* The function uses only the **anon key + the caller's JWT**, so RLS applies to every query.
* The **service-role key is never used** anywhere in this repo.

## 2. Project structure

```
supabase/
  config.toml
  migrations/
    20261215000001_init_schema.sql   # enums, tables, triggers, indexes
    20261215000002_rls_policies.sql  # grants, is_admin(), RLS policies
  seed.sql                           # sample data
  functions/
    announcements/index.ts           # router + CRUD handlers
    _shared/http.ts                  # JSON envelope, CORS, DB-error mapping
    _shared/validate.ts              # payload + query validation
  tests/rls_test.sql                 # pgTAP RLS tests
tests/api_test.sh                    # end-to-end API tests (curl + jq)
.env.example
```

## 3. Environment setup

Prerequisites: [Supabase CLI](https://supabase.com/docs/guides/cli), Docker, `curl`, `jq`.

```bash
# 1. start local Supabase (Postgres, Auth, Studio)
supabase start            # prints API URL + anon key

# 2. apply migrations + seed data
supabase db reset

# 3. serve the function locally
supabase functions serve announcements

# 4. create two users in Studio (http://127.0.0.1:54323) > Authentication > Users
#    e.g. admin@example.com and intern@example.com (tick "Auto Confirm")

# 5. promote one user to admin (SQL editor in Studio)
update public.profiles set role = 'admin'
where id = (select id from auth.users where email = 'admin@example.com');
```

### Deploy to a hosted project

```bash
supabase login
supabase link --project-ref <your-project-ref>
supabase db push
supabase functions deploy announcements
```

`SUPABASE_URL` and `SUPABASE_ANON_KEY` are injected into Edge Functions automatically; no secrets need to be set.

### Environment variables (`.env.example`)

| Variable | Purpose |
|---|---|
| `SUPABASE_URL` | Project API URL |
| `SUPABASE_ANON_KEY` | Public anon key (safe for clients) |
| `ADMIN_EMAIL` / `ADMIN_PASSWORD`, `INTERN_EMAIL` / `INTERN_PASSWORD` | Test accounts used by `tests/api_test.sh` |

## 4. Database schema

**`announcements`**

| Column | Type | Notes |
|---|---|---|
| `id` | uuid PK | `gen_random_uuid()` |
| `title` | text | required, 3–150 chars |
| `summary` | text | optional, ≤ 300 chars |
| `body` | text | required, 1–10 000 chars |
| `track` | text | `NULL` = all tracks |
| `batch` | text | `NULL` = all batches |
| `priority` | enum | `low` · `normal` (default) · `high` · `urgent` |
| `status` | enum | `draft` (default) · `published` · `archived` |
| `published_at` / `archived_at` | timestamptz | set automatically by trigger |
| `created_by` | uuid | `auth.uid()` of the creator |
| `created_at` / `updated_at` | timestamptz | `updated_at` maintained by trigger |

**`profiles`** — `id` (→ `auth.users`), `role` (`intern` | `admin`). Auto-created on signup with role `intern`.

## 5. Access rules (RLS)

| Action | anon | intern (authenticated) | admin |
|---|:--:|:--:|:--:|
| Read published announcements | ✗ | ✓ | ✓ |
| Read draft / archived | ✗ | ✗ | ✓ |
| Create / update / archive / delete | ✗ | ✗ | ✓ |
| Change any profile role | ✗ | ✗ (no UPDATE privilege) | only via SQL as DB owner |

## 6. API reference

**Base URL:** `{SUPABASE_URL}/functions/v1/announcements`

**Headers (all requests):**
```
Authorization: Bearer <user access_token>
apikey: <SUPABASE_ANON_KEY>
Content-Type: application/json
```

Get a token:
```bash
curl -X POST "$SUPABASE_URL/auth/v1/token?grant_type=password" \
  -H "apikey: $SUPABASE_ANON_KEY" -H "Content-Type: application/json" \
  -d '{"email":"admin@example.com","password":"..."}'
# -> use "access_token" from the response
```

### Response format

```jsonc
// success
{ "success": true, "data": { ... }, "meta": { ... } }        // meta only on list

// error
{ "success": false,
  "error": { "code": "VALIDATION_ERROR", "message": "...", "details": [ { "field": "title", "message": "title is required." } ] } }
```

### Endpoints

| Method | Path | Access | Success | Description |
|---|---|---|---|---|
| GET | `/` | any user | 200 | List / filter / search / paginate |
| GET | `/:id` | any user | 200 | Fetch one (interns only see published) |
| POST | `/` | admin | 201 | Create (default status `draft`) |
| PATCH / PUT | `/:id` | admin | 200 | Partial update |
| POST | `/:id/publish` | admin | 200 | Shortcut: status → `published` |
| POST | `/:id/archive` | admin | 200 | Shortcut: status → `archived` |
| DELETE | `/:id` | admin | 200 | **Archive** (soft delete) |
| DELETE | `/:id?hard=true` | admin | 200 | Permanently delete |

### List query parameters — `GET /`

| Param | Values | Default |
|---|---|---|
| `status` | `draft` `published` `archived` | all except archived |
| `priority` | `low` `normal` `high` `urgent` | – |
| `track` | e.g. `Backend Development` | – |
| `batch` | e.g. `Batch-1` | – |
| `include_global` | `true` / `false` – also return items with no track/batch (applies to `track`/`batch` filters) | `true` |
| `q` | text search in title + summary | – |
| `sort` | `created_at` `updated_at` `published_at` `priority` `title` | `created_at` |
| `order` | `asc` `desc` | `desc` |
| `page`, `limit` | ints, `limit` ≤ 100 | `1`, `20` |

### Examples

**Create** — `POST /`
```json
{
  "title": "Backend Track: Supabase Workshop",
  "summary": "Hands-on RLS session",
  "body": "Bring your laptop. We will build policies together.",
  "track": "Backend Development",
  "batch": "Batch-1",
  "priority": "high"
}
```
→ `201 Created` (+ `Location` header)
```json
{
  "success": true,
  "data": {
    "id": "6f1c0d52-8a3e-4b0a-9a55-3d6a3c1b7e10",
    "title": "Backend Track: Supabase Workshop",
    "summary": "Hands-on RLS session",
    "body": "Bring your laptop. We will build policies together.",
    "track": "Backend Development",
    "batch": "Batch-1",
    "priority": "high",
    "status": "draft",
    "published_at": null,
    "archived_at": null,
    "created_by": "a1b2c3d4-0000-0000-0000-000000000001",
    "created_at": "2026-12-15T10:00:00.000Z",
    "updated_at": "2026-12-15T10:00:00.000Z"
  }
}
```

**List with filters** — `GET /?track=Backend%20Development&priority=high&status=published&page=1&limit=10`
```json
{
  "success": true,
  "data": [ { "id": "...", "title": "...", "status": "published", "...": "..." } ],
  "meta": { "page": 1, "limit": 10, "total": 1, "total_pages": 1 }
}
```

**Publish** — `PATCH /:id` with `{ "status": "published" }` → `200`, `published_at` is set automatically.

**Archive** — `DELETE /:id` → `200` with `"status": "archived"`.

**Hard delete** — `DELETE /:id?hard=true` → `200`
```json
{ "success": true, "data": { "id": "6f1c0d52-...", "deleted": true } }
```

**Validation error** — `POST /` with `{ "body": "x", "status": "live" }` → `422`
```json
{
  "success": false,
  "error": {
    "code": "VALIDATION_ERROR",
    "message": "Request validation failed.",
    "details": [
      { "field": "status", "message": "status must be one of: draft, published, archived." },
      { "field": "title",  "message": "title is required." }
    ]
  }
}
```

### Status codes & error codes

| HTTP | `error.code` | When |
|---|---|---|
| 200 / 201 | – | Success / created |
| 400 | `INVALID_JSON`, `INVALID_ID` | Malformed JSON body or non-UUID id |
| 401 | `UNAUTHORIZED` | Missing, malformed or expired token |
| 403 | `FORBIDDEN` | Valid user without the admin role |
| 404 | `NOT_FOUND` | Unknown id, unknown route, or draft requested by an intern |
| 405 | `METHOD_NOT_ALLOWED` | Unsupported method (`Allow` header returned) |
| 409 | `CONFLICT` | Unique violation |
| 422 | `VALIDATION_ERROR` | Invalid fields / query params / DB constraint |
| 500 | `INTERNAL_ERROR` | Unexpected error (details logged server-side only) |

## 7. Validation rules

* `title` 3–150 chars (required on create) · `body` 1–10 000 chars (required on create) · `summary` ≤ 300 chars or `null`
* `track` / `batch`: `null` (= all) or 1–50 chars from letters, digits, space and `& / _ + . -`
* `priority` ∈ `low|normal|high|urgent` · `status` ∈ `draft|published|archived`
* Unknown fields are rejected; PATCH needs at least one field
* Query params are validated; search text is sanitised before use in filters
* Validation happens in the API **and** again in the DB via `CHECK` constraints

## 8. Testing

```bash
# RLS policies (pgTAP, runs against local DB)
supabase test db

# End-to-end API tests (needs function served + .env filled)
cp .env.example .env
./tests/api_test.sh
```

`api_test.sh` covers: 401 without token, intern read-only access, intern write → 403, invalid payloads → 400/422,
draft hidden from interns, publish flow, filtering, soft/hard delete and 404 after delete.

## 9. Security notes

* No service-role key in code, config or docs; only the public anon key is used.
* RLS is enabled on every table; `anon` has no table privileges.
* Role is stored in `profiles`, which users cannot modify (no UPDATE privilege) — no self-promotion.
* `is_admin()` is `SECURITY DEFINER` with a pinned `search_path`.
* Database errors are mapped to generic messages; internals are never returned to clients.
