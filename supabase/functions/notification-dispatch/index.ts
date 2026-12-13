import { withSupabase } from "@supabase/server";
import webPush from "web-push";

type PushDevice = {
  id: string;
  endpoint: string;
  p256dh_key: string;
  auth_key: string;
  expires_at: string | null;
};

type ClaimedDelivery = {
  outbox_id: string;
  notification_id: string;
  user_id: string;
  channel: "email" | "email_digest" | "push";
  attempt_number: number;
  lock_token: string;
  email_address: string | null;
  email_mode: "off" | "immediate" | "daily_digest" | "weekly_digest";
  timezone_name: string;
  notification_title: string;
  notification_message: string;
  notification_type: string;
  notification_link: string | null;
  push_devices: PushDevice[] | null;
};

type ProviderResult = {
  outcome: "sent" | "retry" | "failed" | "skipped";
  provider: string;
  statusCode: number | null;
  errorCode: string | null;
  errorSummary: string | null;
};

const MAX_BATCH_SIZE = 50;

function getRequiredEnvironment() {
  const supabaseUrl = Deno.env.get("SUPABASE_URL")?.trim() || "";
  const resendApiKey = Deno.env.get("RESEND_API_KEY")?.trim() || "";
  const fromEmail = Deno.env.get("NOTIFICATION_FROM_EMAIL")?.trim() || "";
  const appBaseUrl = Deno.env.get("NOTIFICATION_APP_BASE_URL")?.trim() || "";
  const vapidPublicKey = Deno.env.get("VAPID_PUBLIC_KEY")?.trim() || "";
  const vapidPrivateKey = Deno.env.get("VAPID_PRIVATE_KEY")?.trim() || "";
  const vapidSubject = Deno.env.get("VAPID_SUBJECT")?.trim() || "";

  let parsedBaseUrl: URL | null = null;
  try {
    parsedBaseUrl = appBaseUrl ? new URL(appBaseUrl) : null;
  } catch {
    parsedBaseUrl = null;
  }

  const appUrlIsSafe = Boolean(
    parsedBaseUrl &&
    parsedBaseUrl.protocol === "https:" &&
    parsedBaseUrl.username === "" &&
    parsedBaseUrl.password === ""
  );

  const emailConfigured = Boolean(
    supabaseUrl &&
    resendApiKey &&
    fromEmail &&
    appUrlIsSafe
  );

  const pushConfigured = Boolean(
    supabaseUrl &&
    vapidPublicKey &&
    vapidPrivateKey &&
    vapidSubject &&
    appUrlIsSafe
  );

  const channels: string[] = [];
  if (emailConfigured) channels.push("email", "email_digest");
  if (pushConfigured) channels.push("push");

  return {
    supabaseUrl,
    resendApiKey,
    fromEmail,
    appBaseUrl: appUrlIsSafe ? parsedBaseUrl!.origin : "",
    vapidPublicKey,
    vapidPrivateKey,
    vapidSubject,
    channels
  };
}

function safeNotificationUrl(rawLink: string | null, appBaseUrl: string): string {
  const base = new URL(appBaseUrl);
  if (!rawLink || !rawLink.startsWith("/") || rawLink.startsWith("//") || rawLink.includes("\\")) {
    return new URL("/", base).toString();
  }

  try {
    const candidate = new URL(rawLink, base);
    return candidate.origin === base.origin ? candidate.toString() : new URL("/", base).toString();
  } catch {
    return new URL("/", base).toString();
  }
}

async function sendEmail(
  apiKey: string,
  from: string,
  to: string,
  subject: string,
  text: string
): Promise<ProviderResult> {
  try {
    const response = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: {
        "Authorization": `Bearer ${apiKey}`,
        "Content-Type": "application/json"
      },
      body: JSON.stringify({ from, to: [to], subject, text }),
      signal: AbortSignal.timeout(15000)
    });

    if (response.ok) {
      return {
        outcome: "sent",
        provider: "resend",
        statusCode: response.status,
        errorCode: null,
        errorSummary: null
      };
    }

    const retryable = response.status === 429 || response.status >= 500;
    return {
      outcome: retryable ? "retry" : "failed",
      provider: "resend",
      statusCode: response.status,
      errorCode: `resend_http_${response.status}`,
      errorSummary: retryable
        ? "The email provider returned a temporary error."
        : "The email provider rejected the delivery request."
    };
  } catch (error) {
    const name = error instanceof Error ? error.name : "provider_error";
    return {
      outcome: "retry",
      provider: "resend",
      statusCode: null,
      errorCode: name.slice(0, 80),
      errorSummary: "The email provider could not be reached."
    };
  }
}

async function completeDelivery(
  admin: { rpc: (name: string, args: Record<string, unknown>) => Promise<{ data: unknown; error: { message: string } | null }> },
  delivery: ClaimedDelivery,
  result: ProviderResult
): Promise<void> {
  const { data, error } = await admin.rpc("complete_notification_delivery", {
    p_outbox_id: delivery.outbox_id,
    p_lock_token: delivery.lock_token,
    p_outcome: result.outcome,
    p_provider: result.provider,
    p_provider_status_code: result.statusCode,
    p_error_code: result.errorCode,
    p_error_summary: result.errorSummary
  });

  if (error) throw new Error("Delivery completion could not be recorded.");
  if (data !== true) throw new Error("The delivery lease was no longer active.");
}

async function sendPush(
  admin: { rpc: (name: string, args: Record<string, unknown>) => Promise<{ data: unknown; error: { message: string } | null }> },
  delivery: ClaimedDelivery,
  devices: PushDevice[],
  appBaseUrl: string
): Promise<ProviderResult> {
  if (!devices.length) {
    return {
      outcome: "skipped",
      provider: "web-push",
      statusCode: null,
      errorCode: "no_active_devices",
      errorSummary: "No active browser device is registered."
    };
  }

  const url = safeNotificationUrl(delivery.notification_link, appBaseUrl);
  // Keep lock-screen text generic; confidential notification details stay in-app.
  const payload = JSON.stringify({
    title: "BelieversMeet",
    body: "You have a new notification. Sign in to view it.",
    url,
    tag: delivery.notification_id
  });

  let sentCount = 0;
  let transientCount = 0;
  let permanentCount = 0;

  for (const device of devices) {
    try {
      await webPush.sendNotification(
        {
          endpoint: device.endpoint,
          keys: {
            p256dh: device.p256dh_key,
            auth: device.auth_key
          }
        },
        payload,
        { TTL: 3600, urgency: "normal", topic: delivery.notification_id.slice(0, 32) }
      );
      sentCount += 1;
    } catch (error) {
      const statusCode = Number((error as { statusCode?: number }).statusCode || 0);
      if (statusCode === 404 || statusCode === 410) {
        permanentCount += 1;
        const revoked = await admin.rpc("revoke_notification_push_device_for_worker", {
          p_subscription_id: device.id
        });
        if (revoked.error) transientCount += 1;
      } else {
        transientCount += 1;
      }
    }
  }

  if (sentCount > 0) {
    return {
      outcome: "sent",
      provider: "web-push",
      statusCode: 201,
      errorCode: null,
      errorSummary: null
    };
  }
  if (permanentCount > 0 && transientCount === 0) {
    return {
      outcome: "skipped",
      provider: "web-push",
      statusCode: 410,
      errorCode: "all_devices_expired",
      errorSummary: "All registered browser devices have expired or unsubscribed."
    };
  }
  return {
    outcome: "retry",
    provider: "web-push",
    statusCode: null,
    errorCode: "push_delivery_unavailable",
    errorSummary: "No registered browser device accepted the notification."
  };
}

export default {
  fetch: withSupabase({ auth: "secret" }, async (request, ctx) => {
    if (request.method !== "POST") {
      return Response.json({ error: "Method not allowed." }, { status: 405 });
    }

    const config = getRequiredEnvironment();
    // Never claim work if the provider for that channel is not configured.
    if (!config.channels.length) {
      return Response.json(
        {
          status: "not_configured",
          message: "No notification delivery provider is configured. Queued jobs were left untouched."
        },
        { status: 503 }
      );
    }

    if (config.vapidPublicKey && config.vapidPrivateKey && config.vapidSubject) {
      webPush.setVapidDetails(
        config.vapidSubject,
        config.vapidPublicKey,
        config.vapidPrivateKey
      );
    }

    const limitValue = Number(new URL(request.url).searchParams.get("limit") || "30");
    const batchSize = Number.isFinite(limitValue)
      ? Math.max(1, Math.min(MAX_BATCH_SIZE, Math.floor(limitValue)))
      : 30;
    const lockToken = crypto.randomUUID();

    const { data, error } = await ctx.supabaseAdmin.rpc("claim_notification_delivery_batch_for_channels", {
      p_limit: batchSize,
      p_lock_token: lockToken,
      p_channels: config.channels
    });

    if (error) {
      return Response.json({ error: "Notification delivery queue could not be claimed." }, { status: 500 });
    }

    const deliveries = (Array.isArray(data) ? data : []) as ClaimedDelivery[];
    let sent = 0;
    let retry = 0;
    let failed = 0;
    let skipped = 0;

    const immediate = deliveries.filter(item => item.channel === "email");
    const pushRows = deliveries.filter(item => item.channel === "push");
    const digestGroups = new Map<string, ClaimedDelivery[]>();

    for (const item of deliveries.filter(item => item.channel === "email_digest")) {
      const group = digestGroups.get(item.user_id) || [];
      group.push(item);
      digestGroups.set(item.user_id, group);
    }

    const emailJobs: Array<{ items: ClaimedDelivery[]; subject: string; text: string }> = [];

    for (const item of immediate) {
      const link = safeNotificationUrl(item.notification_link, config.appBaseUrl);
      emailJobs.push({
        items: [item],
        subject: "New notification from BelieversMeet",
        text: `A new notification is waiting in your BelieversMeet account. Sign in to view it securely:\\n\\n${link}`
      });
    }

    for (const items of digestGroups.values()) {
      const link = safeNotificationUrl(items[0]?.notification_link || null, config.appBaseUrl);
      emailJobs.push({
        items,
        subject: "Your BelieversMeet notification digest",
        text: `You have ${items.length} new notifications in your BelieversMeet account. Sign in to view them securely:\\n\\n${link}`
      });
    }

    for (const job of emailJobs) {
      const result = await sendEmail(
        config.resendApiKey,
        config.fromEmail,
        job.items[0].email_address || "",
        job.subject,
        job.text
      );
      for (const item of job.items) {
        await completeDelivery(ctx.supabaseAdmin, item, result);
        if (result.outcome === "sent") sent += 1;
        else if (result.outcome === "retry") retry += 1;
        else if (result.outcome === "failed") failed += 1;
        else skipped += 1;
      }
    }

    for (const item of pushRows) {
      const result = await sendPush(
        ctx.supabaseAdmin,
        item,
        Array.isArray(item.push_devices) ? item.push_devices : [],
        config.appBaseUrl
      );
      await completeDelivery(ctx.supabaseAdmin, item, result);
      if (result.outcome === "sent") sent += 1;
      else if (result.outcome === "retry") retry += 1;
      else if (result.outcome === "failed") failed += 1;
      else skipped += 1;
    }

    return Response.json({
      claimed: deliveries.length,
      sent,
      retry,
      failed,
      skipped,
      dispatchEnabled: true
    });
  })
};
