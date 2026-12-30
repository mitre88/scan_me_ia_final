import { z } from "zod";
import type { Provider } from "./providers.js";
import { locales, mediaTypes } from "./schema.js";

// Vercel rejects bodies over 4.5 MB, so this leaves room for the JSON around the image.
const maxImageCharacters = 4_200_000;

const BodySchema = z.object({
  image: z.string().min(1).max(maxImageCharacters).regex(/^[A-Za-z0-9+/]+={0,2}$/),
  media_type: z.enum(mediaTypes),
  locale: z.enum(locales).catch("en"),
});

export interface Dependencies {
  identifyCaller(token: string): Promise<string | null>;
  isRateLimited(request: Request, caller: string): Promise<boolean>;
  providers: Provider[];
}

const reply = (status: number, body: unknown) =>
  Response.json(body, { status, headers: { "Cache-Control": "no-store" } });

const failure = (status: number, code: string) => reply(status, { error: { code } });

export function createHandler({ identifyCaller, isRateLimited, providers }: Dependencies) {
  return async function handle(request: Request): Promise<Response> {
    const token = request.headers.get("authorization")?.match(/^Bearer (\S+)$/)?.[1];
    const caller = token ? await identifyCaller(token) : null;
    if (!caller) return failure(401, "unauthorized");

    try {
      if (await isRateLimited(request, caller)) return failure(429, "rate_limited");
    } catch (error) {
      console.error("rate limit check failed", errorSummary(error));
      return failure(503, "unavailable");
    }

    const body = BodySchema.safeParse(await request.json().catch(() => null));
    if (!body.success) return failure(400, "invalid_image");

    const image = { data: body.data.image, mediaType: body.data.media_type };
    for (const provider of providers) {
      const started = Date.now();
      try {
        const document = await provider.extract(image, body.data.locale);
        console.log("scan", provider.name, "ok", Date.now() - started);
        return reply(200, { document });
      } catch (error) {
        console.error("scan", provider.name, "failed", Date.now() - started, errorSummary(error));
      }
    }
    return failure(502, "extraction_failed");
  };
}

// Never logs messages from providers: they can quote the document.
function errorSummary(error: unknown): string {
  if (!(error instanceof Error)) return "unknown";
  const status = "status" in error ? ` ${String(error.status)}` : "";
  return `${error.constructor.name}${status}`;
}
