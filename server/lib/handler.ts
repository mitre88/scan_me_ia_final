import { z } from "zod";
import type { Provider } from "./providers.js";
import { locales, mediaTypes } from "./schema.js";

// Vercel rejects bodies over 4.5 MB, so this leaves room for the JSON around the image.
const maxImageCharacters = 4_200_000;
const maxRequestBytes = 4_500_000;
const maxAuthHeaderCharacters = 16_384;

// Keep worst-case execution safely below Vercel's 60 s maxDuration and client URLSession timeout.
// Primary gets up to 30 s; fallback gets the remaining share of the 52 s total budget.
const defaultTotalBudgetMs = 52_000;
const defaultPrimaryCapMs = 30_000;
const defaultFallbackReserveMs = 15_000;
const defaultSingleProviderCapMs = 52_000;

const BodySchema = z.object({
  image: z
    .string()
    .min(4)
    .max(maxImageCharacters)
    .refine((value) => value.length % 4 === 0)
    .regex(/^[A-Za-z0-9+/]+={0,2}$/),
  media_type: z.enum(mediaTypes),
  locale: z.enum(locales).catch("en"),
});

export interface TimeBudgetOptions {
  totalMs?: number;
  primaryCapMs?: number;
  fallbackReserveMs?: number;
  singleProviderCapMs?: number;
}

export interface Dependencies {
  identifyCaller(token: string): Promise<string | null>;
  isRateLimited(request: Request, caller: string): Promise<boolean>;
  providers: Provider[];
  budget?: TimeBudgetOptions;
}

const reply = (status: number, body: unknown) =>
  Response.json(body, { status, headers: { "Cache-Control": "no-store" } });

const failure = (status: number, code: string) => reply(status, { error: { code } });

export function createHandler({ identifyCaller, isRateLimited, providers, budget }: Dependencies) {
  const totalMs = budget?.totalMs ?? defaultTotalBudgetMs;
  const primaryCapMs = budget?.primaryCapMs ?? Math.min(defaultPrimaryCapMs, Math.floor((totalMs * 30) / 52));
  const fallbackReserveMs = budget?.fallbackReserveMs ?? Math.min(defaultFallbackReserveMs, Math.floor((totalMs * 15) / 52));
  const singleCapMs = budget?.singleProviderCapMs ?? totalMs;
  const minAttemptMs = Math.min(1_500, Math.max(10, Math.floor(totalMs * 0.1)));

  return async function handle(request: Request): Promise<Response> {
    const deadline = Date.now() + totalMs;

    const authHeader = request.headers.get("authorization");
    const token =
      authHeader && authHeader.length <= maxAuthHeaderCharacters
        ? authHeader.match(/^Bearer (\S+)$/)?.[1]
        : undefined;
    const caller = token ? await identifyCaller(token) : null;
    if (!caller) return failure(401, "unauthorized");

    try {
      if (await isRateLimited(request, caller)) return failure(429, "rate_limited");
    } catch (error) {
      console.error("rate limit check failed", errorSummary(error));
      return failure(503, "unavailable");
    }

    const rawJson = await readBoundedJson(request, maxRequestBytes, deadline);
    const body = BodySchema.safeParse(rawJson);
    if (!body.success) return failure(400, "invalid_image");

    const image = { data: body.data.image, mediaType: body.data.media_type };
    for (let index = 0; index < providers.length; index++) {
      const provider = providers[index]!;
      if (request.signal?.aborted) break;

      const remaining = deadline - Date.now();
      if (remaining < minAttemptMs) break;

      const hasFallback = index < providers.length - 1;
      const attemptTimeoutMs = hasFallback
        ? Math.min(primaryCapMs, Math.max(Math.floor(remaining / 2), remaining - fallbackReserveMs))
        : Math.min(singleCapMs, remaining);
      if (attemptTimeoutMs < minAttemptMs) break;

      const started = Date.now();
      try {
        const document = await extractWithTimeout(
          provider,
          image,
          body.data.locale,
          attemptTimeoutMs,
          request.signal,
        );
        // A successful response and a disconnect can settle in the same turn.
        if (request.signal.aborted) break;
        // A metadata-only response must fall through to the next provider or local OCR.
        if (!document.raw_text?.trim()) throw new Error("Missing transcription");
        console.log("scan", provider.name, "ok", Date.now() - started);
        return reply(200, { document });
      } catch (error) {
        console.error("scan", provider.name, "failed", Date.now() - started, errorSummary(error));
      }
    }
    return failure(502, "extraction_failed");
  };
}

async function readBoundedJson(request: Request, maxBytes: number, deadline: number): Promise<unknown> {
  const contentLength = request.headers.get("content-length");
  if (contentLength !== null) {
    const parsedLength = Number(contentLength);
    if (!Number.isFinite(parsedLength) || parsedLength < 0 || parsedLength > maxBytes) {
      return null;
    }
  }
  if (!request.body) return null;

  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let totalBytes = 0;
  let stopped = false;
  const stopReading = () => {
    if (stopped) return;
    stopped = true;
    // Cancel settles a pending read immediately. The source's own cleanup may never finish.
    void reader.cancel().catch(() => {});
  };
  const timer = setTimeout(stopReading, Math.max(0, deadline - Date.now()));
  request.signal.addEventListener("abort", stopReading, { once: true });
  try {
    if (request.signal.aborted || Date.now() >= deadline) stopReading();
    while (true) {
      const { done, value } = await reader.read();
      // Cancellation also reports done, but a partial upload cannot be treated as EOF.
      if (stopped || Date.now() >= deadline) {
        stopReading();
        return null;
      }
      if (done) break;
      totalBytes += value.byteLength;
      if (totalBytes > maxBytes) {
        stopReading();
        return null;
      }
      chunks.push(value);
    }
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
    request.signal.removeEventListener("abort", stopReading);
    reader.releaseLock();
  }

  try {
    const merged = Buffer.concat(chunks, totalBytes);
    return JSON.parse(merged.toString("utf8"));
  } catch {
    return null;
  }
}

async function extractWithTimeout(
  provider: Provider,
  image: { data: string; mediaType: "image/jpeg" | "image/png" | "image/webp" },
  locale: "es" | "en" | "fr",
  timeoutMs: number,
  parentSignal?: AbortSignal,
) {
  const controller = new AbortController();
  let timer: ReturnType<typeof setTimeout> | undefined;
  const onParentAbort = () => controller.abort(parentSignal?.reason ?? new Error("Request aborted"));

  if (parentSignal) {
    if (parentSignal.aborted) {
      onParentAbort();
    } else {
      parentSignal.addEventListener("abort", onParentAbort, { once: true });
    }
  }

  const timeoutPromise = new Promise<never>((_, reject) => {
    const onAbort = () => {
      reject(controller.signal.reason instanceof Error ? controller.signal.reason : new Error("Provider aborted"));
    };
    if (controller.signal.aborted) {
      onAbort();
      return;
    }
    controller.signal.addEventListener("abort", onAbort, { once: true });
    timer = setTimeout(() => {
      const err = new Error("Provider timed out");
      err.name = "TimeoutError";
      controller.abort(err);
    }, timeoutMs);
  });

  try {
    return await Promise.race([provider.extract(image, locale, controller.signal), timeoutPromise]);
  } finally {
    if (timer !== undefined) clearTimeout(timer);
    if (parentSignal) parentSignal.removeEventListener("abort", onParentAbort);
  }
}

// Never logs messages from providers: they can quote the document.
function errorSummary(error: unknown): string {
  if (!(error instanceof Error)) return "unknown";
  const name = error.name && error.name !== "Error" ? error.name : error.constructor.name;
  const status = "status" in error ? ` ${String(error.status)}` : "";
  return `${name}${status}`;
}
