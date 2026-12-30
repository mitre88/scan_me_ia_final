import { checkRateLimit } from "@vercel/firewall";
import { identifyCaller } from "../lib/auth.js";
import { createHandler } from "../lib/handler.js";
import { anthropicProvider, openAIProvider } from "../lib/providers.js";

async function isRateLimited(request: Request, caller: string): Promise<boolean> {
  if (!process.env.VERCEL) return false;
  const { rateLimited, error } = await checkRateLimit("scan", { request, rateLimitKey: caller, timeout: 2_000 });
  // Without a working rule, a paid API would have no limit.
  if (error) throw new Error(`rate limit ${error}`);
  return rateLimited;
}

export const POST = createHandler({
  identifyCaller,
  isRateLimited,
  providers: [
    ...(process.env.ANTHROPIC_API_KEY?.trim() ? [anthropicProvider()] : []),
    ...(process.env.OPENAI_API_KEY?.trim() ? [openAIProvider()] : []),
  ],
});
