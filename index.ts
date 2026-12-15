// Internship Announcement Management API  (Supabase Edge Function)
//
// Security model:
//  - Uses ONLY the anon key + the caller's JWT, so Postgres RLS is enforced for every query.
//  - The service-role key is never used or referenced anywhere in this project.
//  - Role check (admin) is also done up-front so we can return a clean 403.

import { createClient, type SupabaseClient } from "npm:@supabase/supabase-js@2";
import { corsHeaders, fail, fromDbError, ok } from "../_shared/http.ts";
import { parseAnnouncement, parseListQuery, UUID_RE } from "../_shared/validate.ts";

const COLUMNS =
  "id,title,summary,body,track,batch,priority,status,published_at,archived_at,created_by,created_at,updated_at";

// deno-lint-ignore no-explicit-any
type Db = SupabaseClient<any, "public", any>;

// ---------------------------------------------------------------- handlers
async function listAnnouncements(db: Db, url: URL) {
  const { filters: f, errors } = parseListQuery(url.searchParams);
  if (errors.length) return fail(422, "VALIDATION_ERROR", "Invalid query parameters.", errors);

  let q = db.from("announcements").select(COLUMNS, { count: "exact" });

  // Archived items are hidden unless explicitly requested with ?status=archived
  q = f.status ? q.eq("status", f.status) : q.neq("status", "archived");
  if (f.priority) q = q.eq("priority", f.priority);

  if (f.track) q = f.includeGlobal ? q.or(`track.eq."${f.track}",track.is.null`) : q.eq("track", f.track);
  if (f.batch) q = f.includeGlobal ? q.or(`batch.eq."${f.batch}",batch.is.null`) : q.eq("batch", f.batch);
  if (f.q) q = q.or(`title.ilike."%${f.q}%",summary.ilike."%${f.q}%"`);

  const from = (f.page - 1) * f.limit;
  q = q
    .order(f.sort, { ascending: f.order === "asc", nullsFirst: false })
    .order("id", { ascending: true })
    .range(from, from + f.limit - 1);

  const { data, error, count } = await q;
  const total = count ?? 0;
  const meta = { page: f.page, limit: f.limit, total, total_pages: Math.ceil(total / f.limit) };

  if (error) {
    if (error.code === "PGRST103") return ok([], meta); // page beyond last page
    return fromDbError(error);
  }
  return ok(data, meta);
}

async function getAnnouncement(db: Db, id: string) {
  const { data, error } = await db.from("announcements").select(COLUMNS).eq("id", id).maybeSingle();
  if (error) return fromDbError(error);
  if (!data) return fail(404, "NOT_FOUND", "Announcement not found.");
  return ok(data);
}

async function createAnnouncement(db: Db, req: Request) {
  const parsed = await readJson(req);
  if (parsed instanceof Response) return parsed;
  const { data: row, errors } = parseAnnouncement(parsed, "create");
  if (errors.length) return fail(422, "VALIDATION_ERROR", "Request validation failed.", errors);

  const { data, error } = await db.from("announcements").insert(row).select(COLUMNS).single();
  if (error) return fromDbError(error);
  return ok(data, undefined, 201, { Location: `${new URL(req.url).pathname.replace(/\/$/, "")}/${data.id}` });
}

async function updateAnnouncement(db: Db, id: string, patch: Record<string, unknown>) {
  const { data, error } = await db.from("announcements").update(patch).eq("id", id).select(COLUMNS).maybeSingle();
  if (error) return fromDbError(error);
  if (!data) return fail(404, "NOT_FOUND", "Announcement not found.");
  return ok(data);
}

async function patchAnnouncement(db: Db, id: string, req: Request) {
  const parsed = await readJson(req);
  if (parsed instanceof Response) return parsed;
  const { data: patch, errors } = parseAnnouncement(parsed, "update");
  if (errors.length) return fail(422, "VALIDATION_ERROR", "Request validation failed.", errors);
  return updateAnnouncement(db, id, patch);
}

async function deleteAnnouncement(db: Db, id: string, hard: boolean) {
  if (!hard) return updateAnnouncement(db, id, { status: "archived" }); // soft delete = archive
  const { data, error } = await db.from("announcements").delete().eq("id", id).select("id").maybeSingle();
  if (error) return fromDbError(error);
  if (!data) return fail(404, "NOT_FOUND", "Announcement not found.");
  return ok({ id: data.id, deleted: true });
}

// ---------------------------------------------------------------- utils
async function readJson(req: Request): Promise<unknown | Response> {
  try {
    return await req.json();
  } catch {
    return fail(400, "INVALID_JSON", "Request body must be valid JSON.");
  }
}

const methodNotAllowed = (allow: string[]) =>
  fail(405, "METHOD_NOT_ALLOWED", `Method not allowed. Allowed: ${allow.join(", ")}.`, undefined, { Allow: allow.join(", ") });

// ---------------------------------------------------------------- router
Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: corsHeaders });

  try {
    const url = new URL(req.url);
    const segs = url.pathname.split("/").filter(Boolean);
    const base = segs.indexOf("announcements");
    if (base === -1) return fail(404, "NOT_FOUND", "Route not found.");
    const rest = segs.slice(base + 1);

    // ---- authentication
    const header = req.headers.get("Authorization") ?? "";
    if (!/^bearer\s+\S+/i.test(header)) {
      return fail(401, "UNAUTHORIZED", "Missing or malformed Authorization header. Use: Bearer <access_token>.");
    }
    const token = header.replace(/^bearer\s+/i, "").trim();

    const db: Db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
      global: { headers: { Authorization: `Bearer ${token}` } },
      auth: { persistSession: false, autoRefreshToken: false },
    });

    const { data: userData, error: userErr } = await db.auth.getUser(token);
    if (userErr || !userData?.user) return fail(401, "UNAUTHORIZED", "Invalid or expired token.");

    const { data: isAdmin, error: roleErr } = await db.rpc("is_admin");
    if (roleErr) return fromDbError(roleErr);
    const requireAdmin = () =>
      isAdmin ? null : fail(403, "FORBIDDEN", "Admin role required for this action.");

    const m = req.method;

    // ---- /announcements
    if (rest.length === 0) {
      if (m === "GET") return await listAnnouncements(db, url);
      if (m === "POST") return requireAdmin() ?? await createAnnouncement(db, req);
      return methodNotAllowed(["GET", "POST", "OPTIONS"]);
    }

    // ---- /announcements/:id[/action]
    const id = rest[0];
    if (!UUID_RE.test(id)) return fail(400, "INVALID_ID", "Announcement id must be a valid UUID.");

    if (rest.length === 1) {
      if (m === "GET") return await getAnnouncement(db, id);
      if (m === "PATCH" || m === "PUT") return requireAdmin() ?? await patchAnnouncement(db, id, req);
      if (m === "DELETE") {
        const denied = requireAdmin();
        if (denied) return denied;
        return await deleteAnnouncement(db, id, url.searchParams.get("hard") === "true");
      }
      return methodNotAllowed(["GET", "PATCH", "PUT", "DELETE", "OPTIONS"]);
    }

    if (rest.length === 2 && (rest[1] === "publish" || rest[1] === "archive")) {
      if (m !== "POST") return methodNotAllowed(["POST", "OPTIONS"]);
      const denied = requireAdmin();
      if (denied) return denied;
      return await updateAnnouncement(db, id, { status: rest[1] === "publish" ? "published" : "archived" });
    }

    return fail(404, "NOT_FOUND", "Route not found.");
  } catch (e) {
    console.error("Unhandled error:", e);
    return fail(500, "INTERNAL_ERROR", "Something went wrong. Please try again later.");
  }
});
