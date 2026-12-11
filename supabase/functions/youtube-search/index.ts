const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Max-Age": "86400",
};

// Preview deployments require an interactive Vercel SSO session. This read-only
// search proxy uses the verified public project domain, which is excluded from
// deployment SSO protection. No church data or payment operation is sent here.
const YOUTUBE_SEARCH_API =
  "https://believersmeet-app.vercel.app/api/youtube-search";

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders,
      "Content-Type": "application/json",
      "Cache-Control": "no-store",
    },
  });
}

Deno.serve(async (request: Request): Promise<Response> => {
  if (request.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: corsHeaders });
  }

  if (request.method !== "POST") {
    return jsonResponse({ error: "Method not allowed." }, 405);
  }

  let body: { q?: unknown };
  try {
    body = await request.json();
  } catch {
    return jsonResponse({ error: "Invalid JSON request body." }, 400);
  }

  const query = typeof body?.q === "string" ? body.q.trim() : "";
  if (!query || query.length > 200) {
    return jsonResponse(
      { error: "Enter a YouTube search query of 1 to 200 characters." },
      400,
    );
  }

  const url = new URL(YOUTUBE_SEARCH_API);
  url.searchParams.set("q", query);

  const controller = new AbortController();
  const timeoutId = setTimeout(() => controller.abort(), 15000);

  try {
    const upstream = await fetch(url, {
      method: "GET",
      headers: { Accept: "application/json" },
      signal: controller.signal,
    });

    const payload = await upstream.json().catch(() => null);

    if (!upstream.ok) {
      const message =
        typeof payload?.error === "string"
          ? payload.error
          : "The YouTube search service could not complete the request.";
      console.error("YouTube search upstream returned HTTP", upstream.status);
      return jsonResponse(
        { error: message },
        upstream.status >= 400 && upstream.status < 600 ? upstream.status : 502,
      );
    }

    if (!Array.isArray(payload)) {
      console.error("YouTube search upstream returned an unexpected response.");
      return jsonResponse(
        { error: "The YouTube search service returned an invalid response." },
        502,
      );
    }

    const results = payload
      .map((item: Record<string, unknown>) => {
        const id =
          typeof item.id === "string"
            ? item.id
            : typeof item.videoId === "string"
              ? item.videoId
              : "";

        if (!id) return null;

        return {
          id,
          videoId: id,
          title: typeof item.title === "string" ? item.title : "",
          description:
            typeof item.description === "string" ? item.description : "",
          channelTitle:
            typeof item.channelTitle === "string" ? item.channelTitle : "",
          thumbnail:
            typeof item.thumbnail === "string" ? item.thumbnail : "",
          publishedAt:
            typeof item.publishedAt === "string" ? item.publishedAt : "",
          url: "https://www.youtube.com/watch?v=" + encodeURIComponent(id),
        };
      })
      .filter((item: unknown) => item !== null);

    return jsonResponse(results);
  } catch (error) {
    console.error(
      "YouTube search proxy request failed:",
      error instanceof Error ? error.name : "Unknown error",
    );
    const message =
      error instanceof Error && error.name === "AbortError"
        ? "YouTube search timed out. Please try again."
        : "The YouTube search service is temporarily unavailable.";
    return jsonResponse({ error: message }, 502);
  } finally {
    clearTimeout(timeoutId);
  }
});
