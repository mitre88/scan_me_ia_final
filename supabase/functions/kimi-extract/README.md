# kimi-extract

Supabase Edge Function used by the iOS app to relay document extraction requests to Moonshot AI.

## Required secrets

- `KIMI_API_KEY`
- `KIMI_BASE_URL` (optional, defaults to `https://api.moonshot.ai/v1/chat/completions`)
- `KIMI_MODEL` (optional, defaults to `kimi-k2-0711-preview`)
- `KIMI_FALLBACK_MODEL` (optional, defaults to `moonshot-v1-8k-vision-preview`)

## Deploy

```bash
supabase functions deploy kimi-extract --project-ref mdiuxixvvkhnwdakjeub
```

## Local invoke payload

```json
{
  "prompt": "Return JSON only",
  "imageDataURL": "data:image/jpeg;base64,..."
}
```
