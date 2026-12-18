import { createClient } from "npm:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
const ALLOWED_ORIGINS = new Set<string>([
  "https://believersmeet-app-git-staging-adoniakasango-3522s-projects.vercel.app",
  "https://believersmeet-app-git-previ-8d5d84-adoniakasango-3522s-projects.vercel.app",
  "https://believersmeet-app-git-previ-163698-adoniakasango-3522s-projects.vercel.app",
]);
const encoder = new TextEncoder();

function corsHeaders(origin: string): Record<string, string> {
  return {
    "Access-Control-Allow-Origin": origin,
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Vary": "Origin",
  };
}

function jsonResponse(origin: string, body: Record<string, unknown>, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders(origin),
      "Content-Type": "application/json",
      "Cache-Control": "no-store",
    },
  });
}

function isAllowedOrigin(origin: string): boolean {
  if (!origin) return false;
  try {
    const parsed = new URL(origin);
    return parsed.protocol === "https:" &&
      parsed.origin === origin &&
      ALLOWED_ORIGINS.has(parsed.origin);
  } catch {
    return false;
  }
}

async function createIpFingerprint(ip: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(SERVICE_ROLE_KEY),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign("HMAC", key, encoder.encode(ip));
  return Array.from(new Uint8Array(signature))
    .map((value) => value.toString(16).padStart(2, "0"))
    .join("");
}

function isUuid(value: unknown): value is string {
  return typeof value === "string" &&
    /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);
}

const MAX_BODY_BYTES = 4096;

type BoundedBodyResult =
  | { status: "ok"; text: string }
  | { status: "too_large" }
  | { status: "invalid" };

async function readBoundedRequestBody(request: Request): Promise<BoundedBodyResult> {
  const contentLength = request.headers.get("content-length");
  if (contentLength !== null) {
    if (!/^\\d+$/.test(contentLength)) return { status: "invalid" };
    if (Number(contentLength) > MAX_BODY_BYTES) return { status: "too_large" };
  }

  const reader = request.body?.getReader();
  if (!reader) return { status: "invalid" };

  const chunks: Uint8Array[] = [];
  let totalBytes = 0;

  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (!value) continue;

      totalBytes += value.byteLength;
      if (totalBytes > MAX_BODY_BYTES) {
        try {
          await reader.cancel();
        } catch {
          // The size limit has already been reached; cancellation is best effort.
        }
        return { status: "too_large" };
      }

      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }

  const bytes = new Uint8Array(totalBytes);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }

  try {
    return { status: "ok", text: new TextDecoder("utf-8", { fatal: true }).decode(bytes) };
  } catch {
    return { status: "invalid" };
  }
}

Deno.serve(async (request: Request): Promise<Response> => {
  const origin = request.headers.get("origin") ?? "";
  if (!isAllowedOrigin(origin)) {
    return new Response("Origin not allowed.", { status: 403 });
  }

  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders(origin) });
  }
  if (request.method !== "POST") {
    return jsonResponse(origin, { error: "Method not allowed." }, 405);
  }
  if (!SUPABASE_URL || !SERVICE_ROLE_KEY) {
    console.error("Church visitor intake service is not configured.");
    return jsonResponse(origin, { error: "Visitor intake is temporarily unavailable." }, 503);
  }

  try {
    const contentType = request.headers.get("content-type") ?? "";
    if (!contentType.toLowerCase().includes("application/json")) {
      return jsonResponse(origin, { error: "Invalid request format." }, 415);
    }

    const boundedBody = await readBoundedRequestBody(request);
    if (boundedBody.status === "too_large") {
      return jsonResponse(origin, { error: "Request is too large." }, 413);
    }
    if (boundedBody.status === "invalid") {
      return jsonResponse(origin, { error: "Invalid request data." }, 400);
    }

    let body: Record<string, unknown>;
    try {
      body = JSON.parse(boundedBody.text) as Record<string, unknown>;
      if (!body || typeof body !== "object" || Array.isArray(body)) {
        return jsonResponse(origin, { error: "Invalid request data." }, 400);
      }
    } catch {
      return jsonResponse(origin, { error: "Invalid request data." }, 400);
    }

    if (body.consentGiven !== true) {
      return jsonResponse(origin, {
        error: "Explicit consent is required to request a church welcome.",
      }, 403);
    }
    if (!isUuid(body.churchId) || !isUuid(body.idempotencyKey)) {
      return jsonResponse(origin, { error: "The visitor request could not be validated." }, 400);
    }

    const clientIp = request.headers.get("cf-connecting-ip")?.trim() ?? "";
    if (!clientIp || clientIp.length > 64) {
      return jsonResponse(origin, { error: "Unable to validate this request. Please try again." }, 503);
    }

    const ipFingerprint = await createIpFingerprint(clientIp);
    const adminClient = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, {
      auth: { autoRefreshToken: false, persistSession: false },
    });

    const { data, error } = await adminClient.rpc("submit_church_visitor_intake", {
      p_church_id: body.churchId,
      p_display_name: typeof body.displayName === "string" ? body.displayName : "",
      p_email: typeof body.email === "string" ? body.email : null,
      p_phone: typeof body.phone === "string" ? body.phone : null,
      p_preferred_contact_method: typeof body.preferredContactMethod === "string"
        ? body.preferredContactMethod
        : "",
      p_capture_source: typeof body.captureSource === "string" ? body.captureSource : "",
      p_consent_version: typeof body.consentVersion === "string" ? body.consentVersion : "",
      p_consent_given: true,
      p_event_id: isUuid(body.eventId) ? body.eventId : null,
      p_ip_fingerprint: ipFingerprint,
      p_idempotency_key: body.idempotencyKey,
    });

    if (error) {
      if (error.code === "55000") {
        return jsonResponse(origin, {
          error: "Too many visitor requests. Please try again later.",
        }, 429);
      }
      if (error.code === "42501") {
        return jsonResponse(origin, {
          error: "Visitor intake is not available for this church.",
        }, 403);
      }
      if (error.code === "22023") {
        return jsonResponse(origin, {
          error: "Please review the visitor details and try again.",
        }, 400);
      }
      console.error("Church visitor intake RPC failed:", error.code || "unknown");
      return jsonResponse(origin, { error: "Visitor intake is temporarily unavailable." }, 503);
    }

    if (!data || data.success !== true || data.received !== true) {
      return jsonResponse(origin, { error: "Visitor intake is temporarily unavailable." }, 503);
    }

    // Do not return visitor IDs, contact data, or whether a matching person exists.
    return jsonResponse(origin, { success: true, received: true }, 201);
  } catch (error) {
    console.error(
      "Church visitor intake request failed:",
      error instanceof Error ? error.name : "unknown",
    );
    return jsonResponse(origin, { error: "Visitor intake could not be completed. Please try again." }, 500);
  }
});
