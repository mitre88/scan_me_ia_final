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
    [{ ...valid, media_type: "image/svg+xml" }], [{ ...valid, image: "A".repeat(4_200_004) }],
  ])("rejects bad bodies %#", async (body) => {
    expect((await call({}, body)).status).toBe(400);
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
