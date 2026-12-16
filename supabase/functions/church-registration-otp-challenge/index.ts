import { createClient } from "npm:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
const ALLOWED_ORIGINS = new Set<string>([
  "https://believersmeet-app.vercel.app",
  "https://believersmeet-app-git-staging-adoniakasango-3522s-projects.vercel.app",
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
  if (ALLOWED_ORIGINS.has(origin)) return true;
  try {
    const parsed = new URL(origin);
    const hostname = parsed.hostname.toLowerCase();
    return parsed.protocol === "https:" &&
      hostname.startsWith("believersmeet-") &&
      hostname.endsWith("-adoniakasango-3522s-projects.vercel.app");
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

Deno.serve(async (request: Request): Promise<Response> => {
  const origin = request.headers.get("origin") ?? "";
  if (!isAllowedOrigin(origin)) return new Response("Origin not allowed.", { status: 403 });

  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders(origin) });
  }
  if (request.method !== "POST") {
    return jsonResponse(origin, { error: "Method not allowed." }, 405);
  }
  if (!SUPABASE_URL || !SERVICE_ROLE_KEY) {
    console.error("Church registration challenge service is not configured.");
    return jsonResponse(origin, { error: "Email verification is temporarily unavailable." }, 503);
  }

  try {
    const contentType = request.headers.get("content-type") ?? "";
    if (!contentType.toLowerCase().includes("application/json")) {
      return jsonResponse(origin, { error: "Invalid request format." }, 415);
    }
    const rawBody = await request.text();
    if (rawBody.length > 4096) return jsonResponse(origin, { error: "Request is too large." }, 413);

    let body: Record<string, unknown>;
    try {
      body = JSON.parse(rawBody) as Record<string, unknown>;
    } catch {
      return jsonResponse(origin, { error: "Invalid request data." }, 400);
    }

    const email = typeof body.email === "string" ? body.email.trim().toLowerCase() : "";
    if (email.length > 254 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
      return jsonResponse(origin, { error: "A valid email address is required." }, 400);
    }

    const clientIp = request.headers.get("cf-connecting-ip")?.trim() ?? "";
    if (!clientIp || clientIp.length > 64) {
      return jsonResponse(origin, { error: "Unable to validate this request. Please try again." }, 503);
    }

    const ipHash = await createIpFingerprint(clientIp);
    const adminClient = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, {
      auth: { autoRefreshToken: false, persistSession: false },
    });
    const { data, error } = await adminClient.rpc("issue_church_registration_otp_challenge", {
      p_email: email,
      p_ip_hash: ipHash,
    });

    if (error) {
      if (error.code === "55000") {
        return jsonResponse(origin, {
          success: false,
          error: "A verification code was requested recently. Please wait before requesting another code.",
        }, 429);
      }
      console.error("Church registration challenge could not be issued:", error.code || "unknown");
      return jsonResponse(origin, { error: "Email verification is temporarily unavailable." }, 503);
    }

    if (data !== true) {
      return jsonResponse(origin, { error: "Email verification is temporarily unavailable." }, 503);
    }

    return jsonResponse(origin, { success: true, emailVerificationRequired: true }, 200);
  } catch (error) {
    console.error("Church registration challenge request failed:", error instanceof Error ? error.name : "unknown");
    return jsonResponse(origin, { error: "Email verification could not be prepared. Please try again." }, 500);
  }
});
