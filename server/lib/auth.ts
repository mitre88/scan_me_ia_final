import { createHash, timingSafeEqual } from "node:crypto";
import { Environment, SignedDataVerifier } from "@apple/app-store-server-library";
import { appleRootCAG3 } from "./apple-root-ca.js";

const bundleId = "com.mitre88.scanmeia";
const appAppleId = 6759355422;
const maxTokenLength = 16_384;
const verifiedCacheMaxEntries = 256;
const verifiedCacheTtlMs = 10 * 60 * 1_000;

// Online checks stay off: an app transaction is signed once and may be read long after.
const verifiers = [Environment.PRODUCTION, Environment.SANDBOX].map(
  (environment) => new SignedDataVerifier([appleRootCAG3], false, environment, bundleId, appAppleId),
);

const digest = (value: string) => createHash("sha256").update(value).digest();

// Stores only SHA-256(token) -> SHA-256(appTransactionId) for verified Apple JWS receipts.
const verifiedCallerCache = new Map<string, { caller: string; expiresAt: number }>();

/**
 * Returns a stable, non-reversible key for a copy of the app that Apple signed
 * (App Store, TestFlight or App Review), or null when the proof is not valid.
 */
export async function identifyCaller(token: string): Promise<string | null> {
  if (!token || token.length > maxTokenLength) return null;

  const tokenDigest = digest(token);
  const devToken = process.env.DEV_ACCESS_TOKEN;
  if (devToken && process.env.VERCEL_ENV !== "production" && timingSafeEqual(tokenDigest, digest(devToken))) {
    return "dev";
  }

  const cacheKey = tokenDigest.toString("hex");
  const now = Date.now();
  const cached = verifiedCallerCache.get(cacheKey);
  if (cached) {
    if (cached.expiresAt > now) return cached.caller;
    verifiedCallerCache.delete(cacheKey);
  }

  for (const verifier of verifiers) {
    try {
      const transaction = await verifier.verifyAndDecodeAppTransaction(token);
      const id = transaction.appTransactionId ?? transaction.deviceVerification;
      if (!id) return null;
      const caller = digest(id).toString("hex");
      if (verifiedCallerCache.size >= verifiedCacheMaxEntries) {
        const oldestKey = verifiedCallerCache.keys().next().value;
        if (oldestKey !== undefined) verifiedCallerCache.delete(oldestKey);
      }
      verifiedCallerCache.set(cacheKey, { caller, expiresAt: now + verifiedCacheTtlMs });
      return caller;
    } catch {
      // Not signed for this environment; try the next one.
    }
  }
  return null;
}
