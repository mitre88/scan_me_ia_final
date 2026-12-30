import { createHash, timingSafeEqual } from "node:crypto";
import { Environment, SignedDataVerifier } from "@apple/app-store-server-library";
import { appleRootCAG3 } from "./apple-root-ca.js";

const bundleId = "com.mitre88.scanmeia";
const appAppleId = 6759355422;

// Online checks stay off: an app transaction is signed once and may be read long after.
const verifiers = [Environment.PRODUCTION, Environment.SANDBOX].map(
  (environment) => new SignedDataVerifier([appleRootCAG3], false, environment, bundleId, appAppleId),
);

const digest = (value: string) => createHash("sha256").update(value).digest();

/**
 * Returns a stable, non-reversible key for a copy of the app that Apple signed
 * (App Store, TestFlight or App Review), or null when the proof is not valid.
 */
export async function identifyCaller(token: string): Promise<string | null> {
  const devToken = process.env.DEV_ACCESS_TOKEN;
  if (devToken && process.env.VERCEL_ENV !== "production" && timingSafeEqual(digest(token), digest(devToken))) {
    return "dev";
  }

  for (const verifier of verifiers) {
    try {
      const transaction = await verifier.verifyAndDecodeAppTransaction(token);
      const id = transaction.appTransactionId ?? transaction.deviceVerification;
      return id ? digest(id).toString("hex") : null;
    } catch {
      // Not signed for this environment; try the next one.
    }
  }
  return null;
}
