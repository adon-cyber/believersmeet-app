import { createClient } from "npm:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
const RATE_LIMIT_SALT = Deno.env.get("MEMBER_SIGNUP_RATE_LIMIT_SALT") ?? "";
const REFERRAL_SOURCES = new Set(["social_media", "friend_family", "church_or_ministry", "search_engine", "event_conference", "online_advertisement", "website_article", "other", "prefer_not_to_say"]);

const ALLOWED_ORIGINS = new Set<string>([
  "https://believersmeet-app.vercel.app",
  "https://believersmeet-app-git-staging-adoniakasango-3522s-projects.vercel.app",
  "https://believersmeet-app-git-previ-3c1f29-adoniakasango-3522s-projects.vercel.app",
  "https://believersmeet-app-git-previ-0d217b-adoniakasango-3522s-projects.vercel.app",
  "https://believersmeet-1w17pvh9q-adoniakasango-3522s-projects.vercel.app",
  "http://127.0.0.1:5500",
  "http://localhost:5500",
]);

const encoder = new TextEncoder();

function corsHeaders(origin: string): Record<string, string> {
  return {
    "Access-Control-Allow-Origin": origin,
    "Access-Control-Allow-Headers":
      "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Vary": "Origin",
  };
}

function jsonResponse(
  origin: string,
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
    encoder.encode(RATE_LIMIT_SALT),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );

  const signature = await crypto.subtle.sign(
    "HMAC",
    key,
    encoder.encode(ip),
  );

  return Array.from(new Uint8Array(signature))
    .map((value) => value.toString(16).padStart(2, "0"))
    .join("");
}

Deno.serve(async (request: Request): Promise<Response> => {
  const origin = request.headers.get("origin") ?? "";

  // Only explicitly allowlisted application origins may call this public signup endpoint.
  if (!isAllowedOrigin(origin)) {
    return new Response("Origin not allowed.", { status: 403 });
  }

  if (request.method === "OPTIONS") {
    return new Response("ok", {
      headers: corsHeaders(origin),
    });
  }

  if (request.method !== "POST") {
    return jsonResponse(origin, { error: "Method not allowed." }, 405);
  }

  // Fail closed if a required server secret is missing.
  if (
    !SUPABASE_URL ||
    !SERVICE_ROLE_KEY ||
    !RATE_LIMIT_SALT
  ) {
    console.error("Member signup server configuration is incomplete.");
    return jsonResponse(
      origin,
      { error: "Signup is temporarily unavailable." },
      503,
    );
  }

  try {
    const contentType = request.headers.get("content-type") ?? "";

    if (!contentType.toLowerCase().includes("application/json")) {
      return jsonResponse(origin, { error: "Invalid request format." }, 415);
    }

    const rawBody = await request.text();

    if (rawBody.length > 12000) {
      return jsonResponse(origin, { error: "Request is too large." }, 413);
    }

    let body: Record<string, unknown>;

    try {
      body = JSON.parse(rawBody) as Record<string, unknown>;
    } catch {
      return jsonResponse(origin, { error: "Invalid request data." }, 400);
    }

    const fullName =
      typeof body.fullName === "string" ? body.fullName.trim() : "";

    const email =
      typeof body.email === "string" ? body.email.trim().toLowerCase() : "";

    const password =
      typeof body.password === "string" ? body.password : "";

    const joinCode =
      typeof body.joinCode === "string" ? body.joinCode.trim() : "";

    const referralSource =
      typeof body.referralSource === "string" ? body.referralSource.trim() : "";

    if (referralSource && !REFERRAL_SOURCES.has(referralSource)) {
      return jsonResponse(origin, { error: "Choose a valid referral source." }, 400);
    }

    if (fullName.length < 2 || fullName.length > 100) {
      return jsonResponse(
        origin,
        { error: "Enter your full name (2â€“100 characters)." },
        400,
      );
    }

    if (
      email.length > 254 ||
      !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)
    ) {
      return jsonResponse(origin, { error: "Enter a valid email address." }, 400);
    }

    const passwordChecks = [
      password.length === 8,
      /[a-z]/.test(password),
      /[A-Z]/.test(password),
      /[0-9]/.test(password),
      /[^A-Za-z0-9]/.test(password),
    ];

    if (!passwordChecks.every(Boolean)) {
      return jsonResponse(
        origin,
        {
          error:
            "Your password must be exactly 8 characters and include uppercase, lowercase, a number, and a special character.",
        },
        400,
      );
    }

    if (joinCode.length < 3 || joinCode.length > 64) {
      return jsonResponse(origin, { error: "Enter a valid church code." }, 400);
    }


    // Use the Cloudflare-provided client IP header.
    // Do not fall back to caller-controlled forwarding headers.
    const clientIp = request.headers.get("cf-connecting-ip")?.trim() ?? "";

    if (!clientIp || clientIp.length > 64) {
      console.error("Client IP header is unavailable.");
      return jsonResponse(
        origin,
        { error: "Unable to validate this request. Please try again." },
        503,
      );
    }

    // The church join code is the membership proof. Keep server-side IP rate limiting
    // and database validation before Supabase Auth creates the unconfirmed account.

    // This client is server-side only and uses the service-role credential.
    const adminClient = createClient(
      SUPABASE_URL,
      SERVICE_ROLE_KEY,
      {
        auth: {
          autoRefreshToken: false,
          persistSession: false,
        },
      },
    );

    // Fingerprint the IP without storing its raw value; used only for rate limiting.
    const ipHash = await createIpFingerprint(clientIp);

    // Apply rate limiting and validate the approved church code.
    const { data: checkRows, error: checkError } = await adminClient.rpc(
      "check_member_signup_request",
      {
        p_ip_hash: ipHash,
        p_join_code: joinCode,
      },
    );

    if (checkError) {
      console.error("Signup eligibility check failed:", checkError.code);
      return jsonResponse(
        origin,
        { error: "Signup is temporarily unavailable. Please try again." },
        503,
      );
    }

    const check = Array.isArray(checkRows) ? checkRows[0] : null;

    if (!check?.request_allowed) {
      return jsonResponse(
        origin,
        { error: "Too many signup attempts. Please try again later." },
        429,
      );
    }

    if (!check.church_code_valid) {
      return jsonResponse(
        origin,
        { error: "Invalid church code or church is not approved." },
        400,
      );
    }

    // The approved church join code is the membership security check.
    // Create the ordinary member account as confirmed so this flow does not require
    // an email confirmation step. This privileged operation stays server-side.
    const { data: created, error: createError } =
      await adminClient.auth.admin.createUser({
        email,
        password,
        email_confirm: true,
        user_metadata: {
          full_name: fullName,
          account_identity_type: "member",
          ...(referralSource ? { referral_source: referralSource } : {}),
        },
      });

    if (createError || !created.user) {
      // Do not disclose whether an email address already has an account.
      console.warn("Member account creation was not completed.");
      return jsonResponse(
        origin,
        {
          error:
            "Unable to create this account. If you already have an account, please sign in instead.",
        },
        409,
      );
    }

    return jsonResponse(origin, { success: true }, 201);
  } catch (error) {
    console.error("Member signup failed:", error);
    return jsonResponse(
      origin,
      { error: "Signup could not be completed. Please try again." },
      500,
    );
  }
});
