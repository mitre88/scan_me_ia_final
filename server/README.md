# ScanMeIA server

Receives a document image from the app, extracts its data with an AI provider and returns it. It stores nothing.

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

To use a local or preview server, run a Debug build with `SCAN_API_URL` and `SCAN_DEV_TOKEN` in its environment.
