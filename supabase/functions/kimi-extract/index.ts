const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const defaultBaseURL = "https://api.moonshot.ai/v1/chat/completions";
const defaultModel = "moonshot-v1-8k-vision-preview";
const fallbackModel = "moonshot-v1-8k-vision-preview";

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (request.method !== "POST") {
    return jsonResponse({ error: { message: "Method not allowed" } }, 405);
  }

  const apiKey = Deno.env.get("KIMI_API_KEY");
  if (!apiKey) {
    return jsonResponse({ error: { message: "Missing KIMI_API_KEY secret" } }, 500);
  }

  let body: { prompt?: string; imageDataURL?: string };
  try {
    body = await request.json();
  } catch {
    return jsonResponse({ error: { message: "Invalid JSON body" } }, 400);
  }

  const prompt = body.prompt?.trim();
  const imageDataURL = body.imageDataURL?.trim();

  if (!prompt || !imageDataURL) {
    return jsonResponse(
      { error: { message: "Both prompt and imageDataURL are required" } },
      400,
    );
  }

  const endpoint = Deno.env.get("KIMI_BASE_URL") ?? defaultBaseURL;
  const primaryModel = Deno.env.get("KIMI_MODEL") ?? defaultModel;
  const secondaryModel = Deno.env.get("KIMI_FALLBACK_MODEL") ?? fallbackModel;

  const requestBody = (model: string) => ({
    model,
    temperature: 0.2,
    response_format: { type: "json_object" },
    messages: [
      {
        role: "user",
        content: [
          { type: "text", text: prompt },
          { type: "image_url", image_url: { url: imageDataURL } },
        ],
      },
    ],
  });

  const firstAttempt = await callMoonshot(endpoint, apiKey, requestBody(primaryModel));
  if (firstAttempt.ok) {
    return new Response(firstAttempt.body, {
      status: 200,
      headers: {
        ...corsHeaders,
        "Content-Type": "application/json",
      },
    });
  }

  if (primaryModel != secondaryModel) {
    const secondAttempt = await callMoonshot(endpoint, apiKey, requestBody(secondaryModel));
    if (secondAttempt.ok) {
      return new Response(secondAttempt.body, {
        status: 200,
        headers: {
          ...corsHeaders,
          "Content-Type": "application/json",
        },
      });
    }

    return new Response(secondAttempt.body, {
      status: secondAttempt.status,
      headers: {
        ...corsHeaders,
        "Content-Type": "application/json",
      },
    });
  }

  return new Response(firstAttempt.body, {
    status: firstAttempt.status,
    headers: {
      ...corsHeaders,
      "Content-Type": "application/json",
    },
  });
});

async function callMoonshot(
  endpoint: string,
  apiKey: string,
  payload: unknown,
): Promise<{ ok: boolean; status: number; body: string }> {
  try {
    const response = await fetch(endpoint, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${apiKey}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify(payload),
    });
    return {
      ok: response.ok,
      status: response.status,
      body: await response.text(),
    };
  } catch (error) {
    return {
      ok: false,
      status: 502,
      body: JSON.stringify({
        error: {
          message: error instanceof Error ? error.message : "Upstream request failed",
        },
      }),
    };
  }
}

function jsonResponse(payload: unknown, status = 200): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: {
      ...corsHeaders,
      "Content-Type": "application/json",
    },
  });
}
