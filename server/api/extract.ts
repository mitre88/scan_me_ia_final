import { checkRateLimit } from "@vercel/firewall";
import { identifyCaller } from "../lib/auth.js";
import { createHandler } from "../lib/handler.js";
import { anthropicProvider, openAIProvider } from "../lib/providers.js";

async function isRateLimited(request: Request, caller: string): Promise<boolean> {
  if (!process.env.VERCEL) return false;
  const { rateLimited, error } = await checkRateLimit("scan", { request, rateLimitKey: caller, timeout: 2_000 });
  // A missing rule must not leave a paid API without a limit.
  if (error === "not-found") throw new Error("rate limit rule is missing");
  return rateLimited;
}

export const POST = createHandler({
  identifyCaller,
  isRateLimited,
  providers: [
    ...(process.env.ANTHROPIC_API_KEY ? [anthropicProvider()] : []),
    ...(process.env.OPENAI_API_KEY ? [openAIProvider()] : []),
  ],
});
