import { createClient } from "npm:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")?.trim() ?? "";
const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")?.trim() ?? "";
const VAPID_PUBLIC_KEY = Deno.env.get("VAPID_PUBLIC_KEY")?.trim() ?? "";

function getAllowedOrigin(origin: string | null): string | null {
  if (!origin) return null;

  try {
    const parsed = new URL(origin);
    const local = parsed.protocol === "http:" &&
      ["localhost", "127.0.0.1"].includes(parsed.hostname) &&
      ["4173", "5500"].includes(parsed.port);
    const hostLabel = parsed.hostname.split(".")[0].toLowerCase();
    const vercel = parsed.protocol === "https:" &&
      parsed.hostname.endsWith(".vercel.app") &&
      hostLabel.startsWith("believersmeet");
    const customDomain = parsed.protocol === "https:" &&
      (parsed.hostname === "believersmeet.app" ||
        parsed.hostname.endsWith(".believersmeet.app"));

    return local || vercel || customDomain ? origin : null;
  } catch {
    return null;
  }
}

function corsHeaders(origin: string | null): Record<string, string> {
  const headers: Record<string, string> = {
    "Access-Control-Allow-Headers":
      "authorization, x-client-info, apikey, content-type, x-supabase-api-version",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Vary": "Origin",
  };
  if (origin) headers["Access-Control-Allow-Origin"] = origin;
  return headers;
}

function jsonResponse(
  origin: string | null,
  body: Record<string, unknown>,
  status = 200,
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders(origin),
      "Content-Type": "application/json",
      "Cache-Control": "no-store",
    },
  });
}

Deno.serve(async (request: Request) => {
  const originHeader = request.headers.get("origin");
  const allowedOrigin = getAllowedOrigin(originHeader);

  if (originHeader && !allowedOrigin) {
    return new Response("Forbidden origin", { status: 403 });
  }

  if (request.method === "OPTIONS") {
    return new Response(null, {
      status: 204,
      headers: corsHeaders(allowedOrigin),
    });
  }

  if (request.method !== "POST") {
    return jsonResponse(allowedOrigin, { error: "Method not allowed." }, 405);
  }

  const authorization = request.headers.get("Authorization") ?? "";
  const bearerMatch = authorization.match(/^Bearer\s+(.+)$/i);
  if (!bearerMatch) {
    return jsonResponse(allowedOrigin, { error: "Authentication required." }, 401);
  }

  if (!SUPABASE_URL || !SERVICE_ROLE_KEY) {
    return jsonResponse(
      allowedOrigin,
      { available: false, reason: "push_service_unavailable" },
      503,
    );
  }

  try {
    const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, {
      auth: {
        autoRefreshToken: false,
        persistSession: false,
        detectSessionInUrl: false,
      },
    });

    const { data: authData, error: authError } =
      await admin.auth.getUser(bearerMatch[1].trim());
    const user = authData?.user;

    if (authError || !user) {
      return jsonResponse(
        allowedOrigin,
        { error: "Your session is invalid or has expired." },
        401,
      );
    }

    const { data: profile, error: profileError } = await admin
      .from("profiles")
      .select("status, is_blocked")
      .eq("id", user.id)
      .maybeSingle();

    if (profileError) {
      console.error("Push configuration profile check failed.");
      return jsonResponse(
        allowedOrigin,
        { error: "Unable to verify this account." },
        500,
      );
    }

    if (!profile || profile.status !== "active" || profile.is_blocked === true) {
      return jsonResponse(
        allowedOrigin,
        { error: "This account is not eligible for browser notifications." },
        403,
      );
    }

    // VAPID public keys are intentionally public. The private key is never
    // read by this function or returned to the browser.
    if (!/^[A-Za-z0-9_-]{87}$/.test(VAPID_PUBLIC_KEY)) {
      return jsonResponse(
        allowedOrigin,
        { available: false, reason: "push_not_configured" },
      );
    }

    return jsonResponse(allowedOrigin, {
      available: true,
      applicationServerKey: VAPID_PUBLIC_KEY,
    });
  } catch {
    console.error("Push configuration request failed.");
    return jsonResponse(
      allowedOrigin,
      { error: "Browser notification setup is temporarily unavailable." },
      500,
    );
  }
});
