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

    const invitationToken =
      typeof body.invitationToken === "string"
        ? body.invitationToken.trim().toLowerCase()
        : "";

    const hasInvitation = invitationToken.length > 0;
    const invitationTokenIsValid =
      /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(invitationToken);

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

    if (hasInvitation && (!invitationTokenIsValid || joinCode.length > 0)) {
      return jsonResponse(origin, { error: "This invitation link is not valid." }, 400);
    }

    if (!hasInvitation && (joinCode.length < 3 || joinCode.length > 64)) {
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

    // Church join codes and invitation links are mutually exclusive membership proofs.
    // Both use the same IP rate limit before Supabase Auth creates an unconfirmed account.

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

    // Always apply the established server-side IP rate limit. Invitation signups
    // pass an empty join code so the existing rate-limit counter is reused without
    // treating an invitation token as a church join code.
    const { data: checkRows, error: checkError } = await adminClient.rpc(
      "check_member_signup_request",
      {
        p_ip_hash: ipHash,
        p_join_code: hasInvitation ? "" : joinCode,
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

    if (hasInvitation) {
      const { data: invitationIsValid, error: invitationCheckError } =
        await adminClient.rpc("check_organization_member_invitation_signup", {
          p_invitation_token: invitationToken,
          p_email: email,
        });

      if (invitationCheckError) {
        console.error("Invitation eligibility check failed:", invitationCheckError.code);
        return jsonResponse(
          origin,
          { error: "Invitation signup is temporarily unavailable. Please try again." },
          503,
        );
      }

      if (invitationIsValid !== true) {
        return jsonResponse(
          origin,
          { error: "This invitation is invalid, expired, revoked or does not match this email address." },
          400,
        );
      }
    } else if (!check.church_code_valid) {
      return jsonResponse(
        origin,
        { error: "Invalid church code or church is not approved." },
        400,
      );
    }

    // This endpoint is an eligibility preflight only. Do not use the Auth admin
    // createUser API here: it can mark an address confirmed without proving inbox
    // ownership. The browser now calls auth.signUp so Supabase sends its confirmation
    // OTP through the project's configured SMTP provider.
    return jsonResponse(origin, {
      success: true,
      emailVerificationRequired: true,
      invitationAcceptedViaEmailOtp: hasInvitation,
    }, 200);
  } catch (error) {
    console.error("Member signup failed:", error);
    return jsonResponse(
      origin,
      { error: "Signup could not be completed. Please try again." },
      500,
    );
  }
});
