import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";
import { identifyCaller } from "../lib/auth.js";
import { createHandler, type Dependencies } from "../lib/handler.js";
import type { ExtractedDocument } from "../lib/schema.js";

const document: ExtractedDocument = {
  document_type: "receipt", language: "es", full_name: "Café Prueba", id_number: "A-1", date: "01/02/2026",
  address: null, email: null, phone: null, notes: null, raw_text: "Café Prueba",
};
const ok = (name: string) => ({ name, extract: vi.fn(async () => document) });
const broken = (name: string) => ({ name, extract: vi.fn(async () => { throw new Error("secret document text"); }) });

const valid = { image: "aGVsbG8=", media_type: "image/jpeg", locale: "es" };

function call(overrides: Partial<Dependencies> = {}, body: unknown = valid, headers: Record<string, string> = { Authorization: "Bearer good" }) {
  const handler = createHandler({
    identifyCaller: async (token) => (token === "good" ? "caller" : null),
    isRateLimited: async () => false,
    providers: [ok("first")],
    ...overrides,
  });
  return handler(new Request("https://example.test/api/extract", {
    method: "POST", headers, body: typeof body === "string" ? body : JSON.stringify(body),
  }));
}

describe("extract", () => {
  it("returns the document", async () => {
    const response = await call();
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ document });
  });

  it.each([null, "", " \t\n "])("keeps repeated prices and separators from the backup %#", async (raw_text) => {
    const text = [
      "TICKET LOCAL",
      "Artículo | Cant. | Precio | Importe",
      "Pan A|B |  | 46.90 | 46.90",
      "Café | 1 | 1,189.00 | 1,189.00",
      "TOTAL MXN 1,235.90",
    ].join("\n");
    const order: string[] = [];
    const first = { name: "first", extract: async () => {
      order.push("first");
      return { ...document, raw_text, notes: "discard me" };
    } };
    const backup = { name: "backup", extract: async () => {
      order.push("backup");
      return { ...document, raw_text: text };
    } };
    const response = await call({ providers: [first, backup] });
    expect(order).toEqual(["first", "backup"]);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ document: { ...document, raw_text: text } });
  });

  it("signals extraction failure for local recovery if neither provider returns text", async () => {
    const blank = (name: string) => ({ name, extract: async () => ({ ...document, raw_text: " " }) });
    const response = await call({ providers: [blank("first"), blank("second")] });
    expect(response.status).toBe(502);
    expect(await response.json()).toEqual({ error: { code: "extraction_failed" } });
  });

  it.each([[{}], [{ Authorization: "Bearer bad" }], [{ Authorization: "good" }]])("rejects callers without proof %#", async (headers) => {
    const provider = ok("first");
    expect((await call({ providers: [provider] }, valid, headers as Record<string, string>)).status).toBe(401);
    expect(provider.extract).not.toHaveBeenCalled();
  });

  it("stops at the rate limit before spending", async () => {
    const provider = ok("first");
    expect((await call({ isRateLimited: async () => true, providers: [provider] })).status).toBe(429);
    expect(provider.extract).not.toHaveBeenCalled();
  });

  it("fails closed when the limit cannot be checked", async () => {
    const provider = ok("first");
    expect((await call({ isRateLimited: async () => { throw new Error("down"); }, providers: [provider] })).status).toBe(503);
    expect(provider.extract).not.toHaveBeenCalled();
  });

  it.each([
    ["not json"], [{}], [{ ...valid, image: "" }], [{ ...valid, image: "no base64!" }],
    [{ ...valid, image: "abc" }], [{ ...valid, image: "ab===" }],
    [{ ...valid, media_type: "image/svg+xml" }], [{ ...valid, image: "A".repeat(4_200_004) }],
  ])("rejects bad bodies %#", async (body) => {
    const provider = ok("first");
    expect((await call({ providers: [provider] }, body)).status).toBe(400);
    expect(provider.extract).not.toHaveBeenCalled();
  });

  it("rejects an oversized content-length without calling providers", async () => {
    const provider = ok("first");
    const response = await call(
      { providers: [provider] },
      valid,
      { Authorization: "Bearer good", "Content-Length": "5000000" },
    );
    expect(response.status).toBe(400);
    expect(provider.extract).not.toHaveBeenCalled();
  });

  it.each(["deadline", "disconnect", "oversize"])("stops a pending upload on %s", async (reason) => {
    vi.useFakeTimers();
    try {
      const controller = new AbortController();
      const provider = ok("first");
      const cancel = vi.fn(() => new Promise<void>(() => {}));
      const body = new ReadableStream<Uint8Array>({
        start(stream) {
          // A complete-looking JSON prefix must not be used if the upload never finishes.
          stream.enqueue(new TextEncoder().encode(JSON.stringify(valid)));
          if (reason === "oversize") stream.enqueue(new Uint8Array(4_500_000));
        },
        cancel,
      });
      const handler = createHandler({
        identifyCaller: async () => "caller",
        isRateLimited: async () => false,
        providers: [provider],
        budget: { totalMs: 100 },
      });
      const request = new Request("https://example.test/api/extract", {
        method: "POST", headers: { Authorization: "Bearer good" },
        body, duplex: "half", signal: controller.signal,
      } as RequestInit);
      const pending = handler(request);
      await vi.advanceTimersByTimeAsync(0);
      if (reason !== "oversize") {
        expect(request.body?.locked).toBe(true);
        await vi.advanceTimersByTimeAsync(50);
        expect(cancel).not.toHaveBeenCalled();
        if (reason === "disconnect") controller.abort();
        await vi.advanceTimersByTimeAsync(reason === "deadline" ? 50 : 0);
      }
      expect(cancel).toHaveBeenCalledOnce();
      expect(request.body?.locked).toBe(false);
      expect((await pending).status).toBe(400);
      expect(provider.extract).not.toHaveBeenCalled();
      expect(vi.getTimerCount()).toBe(0);
    } finally {
      vi.useRealTimers();
    }
  });

  it("uses 30 s for the primary and gives the fallback the rest of the 52 s by default", async () => {
    vi.useFakeTimers();
    try {
      let primaryAbortedAtMs = -1;
      let fallbackAbortedAtMs = -1;
      const startedAt = Date.now();

      const hungPrimary = {
        name: "anthropic",
        extract: vi.fn((_img, _loc, signal?: AbortSignal) => new Promise<ExtractedDocument>((_resolve, reject) => {
          signal?.addEventListener("abort", () => {
            primaryAbortedAtMs = Date.now() - startedAt;
            reject(new Error("primary timed out"));
          }, { once: true });
        })),
      };
      const hungFallback = {
        name: "openai",
        extract: vi.fn((_img, _loc, signal?: AbortSignal) => new Promise<ExtractedDocument>((_resolve, reject) => {
          signal?.addEventListener("abort", () => {
            fallbackAbortedAtMs = Date.now() - startedAt;
            reject(new Error("fallback timed out"));
          }, { once: true });
        })),
      };

      const pending = call({ providers: [hungPrimary, hungFallback] });
      await vi.advanceTimersByTimeAsync(29_999);
      expect(primaryAbortedAtMs).toBe(-1);

      await vi.advanceTimersByTimeAsync(1);
      expect(primaryAbortedAtMs).toBe(30_000);
      expect(hungFallback.extract).toHaveBeenCalledOnce();

      await vi.advanceTimersByTimeAsync(21_999);
      expect(fallbackAbortedAtMs).toBe(-1);

      await vi.advanceTimersByTimeAsync(1);
      const response = await pending;
      expect(fallbackAbortedAtMs).toBe(52_000);
      expect(response.status).toBe(502);
    } finally {
      vi.useRealTimers();
    }
  });

  it("reserves time budget for the fallback provider when the primary hangs", async () => {
    let primaryAborted = false;
    const hungPrimary = {
      name: "anthropic",
      extract: vi.fn((_img, _loc, signal?: AbortSignal) => new Promise<ExtractedDocument>((_resolve, reject) => {
        signal?.addEventListener("abort", () => {
          primaryAborted = true;
          reject(new Error("aborted"));
        }, { once: true });
      })),
    };
    const fallback = ok("openai");

    const started = Date.now();
    const response = await call({
      providers: [hungPrimary, fallback],
      budget: { totalMs: 156, primaryCapMs: 90, fallbackReserveMs: 45 },
    });
    const elapsed = Date.now() - started;

    expect(response.status).toBe(200);
    expect(primaryAborted).toBe(true);
    expect(fallback.extract).toHaveBeenCalledOnce();
    expect(elapsed).toBeLessThan(150);
  });

  it("enforces total deadline when all providers hang", async () => {
    const signals: AbortSignal[] = [];
    const hung = (name: string) => ({
      name,
      extract: vi.fn((_img, _loc, signal?: AbortSignal) => {
        if (signal) signals.push(signal);
        return new Promise<ExtractedDocument>(() => {});
      }),
    });

    const started = Date.now();
    const response = await call({
      providers: [hung("anthropic"), hung("openai")],
      budget: { totalMs: 140, primaryCapMs: 60, fallbackReserveMs: 60 },
    });
    const elapsed = Date.now() - started;

    expect(response.status).toBe(502);
    expect(signals.every((s) => s.aborted)).toBe(true);
    expect(elapsed).toBeLessThan(220);
  });

  it("does not invoke fallback provider after client disconnects", async () => {
    const ac = new AbortController();
    const first = {
      name: "anthropic",
      extract: vi.fn(async () => {
        ac.abort();
        throw new Error("client disconnected");
      }),
    };
    const second = ok("openai");
    const handler = createHandler({
      identifyCaller: async () => "caller",
      isRateLimited: async () => false,
      providers: [first, second],
    });
    const response = await handler(new Request("https://example.test/api/extract", {
      method: "POST",
      headers: { Authorization: "Bearer good" },
      body: JSON.stringify(valid),
      signal: ac.signal,
    }));

    expect(response.status).toBe(502);
    expect(second.extract).not.toHaveBeenCalled();
  });

  it.each([
    { stage: "primary", queued: false }, { stage: "backup", queued: false },
    { stage: "primary", queued: true }, { stage: "backup", queued: true },
  ])("drops a late success from $stage after disconnect (queued=$queued)", async ({ stage, queued }) => {
    const ac = new AbortController();
    const late = {
      name: "late",
      extract: vi.fn(async () => {
        if (queued) {
          await Promise.resolve();
          queueMicrotask(() => ac.abort());
        } else {
          ac.abort();
        }
        return document;
      }),
    };
    const empty = { name: "empty", extract: vi.fn(async () => ({ ...document, raw_text: "" })) };
    const unused = ok("unused");
    const handler = createHandler({
      identifyCaller: async () => "fixture",
      isRateLimited: async () => false,
      providers: stage === "primary" ? [late, unused] : [empty, late, unused],
    });
    const response = await handler(new Request("https://example.test/api/extract", {
      method: "POST", headers: { Authorization: "Bearer good" },
      body: JSON.stringify(valid), signal: ac.signal,
    }));
    expect(ac.signal.aborted).toBe(true);
    expect(empty.extract).toHaveBeenCalledTimes(stage === "primary" ? 0 : 1);
    expect(late.extract).toHaveBeenCalledOnce();
    expect(unused.extract).not.toHaveBeenCalled();
    expect(response.status).toBe(502);
    expect(await response.json()).toEqual({ error: { code: "extraction_failed" } });
  });

  it("rejects oversized authorization headers quickly", async () => {
    const provider = ok("first");
    const hugeAuth = { Authorization: `Bearer ${"A".repeat(40_000)}` };
    expect((await call({ providers: [provider] }, valid, hugeAuth)).status).toBe(401);
    expect(provider.extract).not.toHaveBeenCalled();
    expect(await identifyCaller("A".repeat(40_000))).toBeNull();
  });

  it("falls back to the second provider", async () => {
    const first = broken("first"), second = ok("second");
    expect((await call({ providers: [first, second] })).status).toBe(200);
    expect(second.extract).toHaveBeenCalledOnce();
  });

  it("does not leak provider errors", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    const response = await call({ providers: [broken("first")] });
    expect(response.status).toBe(502);
    expect(await response.text()).not.toContain("secret");
    expect(JSON.stringify(log.mock.calls)).not.toContain("secret");
    log.mockRestore();
  });

  it("answers 502 without providers", async () => {
    expect((await call({ providers: [] })).status).toBe(502);
  });
});

describe("identifyCaller", () => {
  it("rejects forged app transactions", async () => {
    const part = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
    for (const receiptType of ["Production", "Sandbox", "Xcode", "LocalTesting"]) {
      const forged = `${part({ alg: "ES256", x5c: [] })}.${part({ receiptType, bundleId: "com.mitre88.scanmeia", appAppleId: 6759355422, appTransactionId: "1" })}.AAAA`;
      expect(await identifyCaller(forged)).toBeNull();
    }
  });

  it("honours the development token only outside production", async () => {
    vi.stubEnv("DEV_ACCESS_TOKEN", "dev-token");
    expect(await identifyCaller("dev-token")).toBe("dev");
    expect(await identifyCaller("other")).toBeNull();
    vi.stubEnv("VERCEL_ENV", "production");
    expect(await identifyCaller("dev-token")).toBeNull();
    vi.unstubAllEnvs();
  });
});

describe("vercel.json", () => {
  it("enables supportsCancellation for api/extract.ts", () => {
    const config = JSON.parse(readFileSync(new URL("../vercel.json", import.meta.url), "utf8"));
    expect(config.functions?.["api/extract.ts"]?.supportsCancellation).toBe(true);
  });
});
