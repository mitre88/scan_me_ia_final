# ScanMeIA server

Receives a document image from the app, extracts its data with an AI provider and returns it. The handler does not persist images or extracted text. It caches up to 256 pairs of hashed receipt and caller identifiers in memory. Entries are valid for ten minutes and are removed on expired lookup or eviction. The firewall receives the hashed caller identifier to limit usage. Technical logs report the provider, outcome and duration.

- Live at https://scanmeia.vercel.app (Vercel project `scanmeia`). It also serves the privacy and support pages.
- `POST /api/extract` needs `Authorization: Bearer <app transaction>`, the App Store proof of download signed by Apple.
- Tries Anthropic first and OpenAI second, using only the providers whose key is set.

## Settings (Vercel environment variables)

| Name | Use |
|---|---|
| `ANTHROPIC_API_KEY`, `OPENAI_API_KEY` | Provider keys. At least one is required. |
| `ANTHROPIC_MODEL`, `OPENAI_MODEL` | Optional. Defaults: `claude-opus-5-6`, `gpt-6.1-terra`. |
| `DEV_ACCESS_TOKEN` | Test access. Preview only; ignored in production. |

The Vercel firewall holds two limits, each per 10 minutes: 15 scans per app copy (rate limit ID `scan`) and 60 API requests per IP. Without the `scan` rule the server answers 503.

## Checks

```sh
npm ci && npm test && npm run typecheck
```

Debug builds of the app accept launch arguments: `-SCAN_API_URL <url>` and `-SCAN_DEV_TOKEN <token>` use a local or preview server, and `-SCAN_SAMPLE_IMAGE <path>` opens with that image.
