# Supabase Setup

Project reference: `mdiuxixvvkhnwdakjeub`

## Edge Function

- Function name: `kimi-extract`
- Public endpoint:

```text
https://mdiuxixvvkhnwdakjeub.supabase.co/functions/v1/kimi-extract
```

## Required secrets

Set these in `Supabase Dashboard > Edge Functions > Secrets`:

- `KIMI_API_KEY`
- `KIMI_BASE_URL`
- `KIMI_MODEL`
- `KIMI_FALLBACK_MODEL`

Suggested values:

```text
KIMI_BASE_URL=https://api.moonshot.ai/v1/chat/completions
KIMI_MODEL=moonshot-v1-8k-vision-preview
KIMI_FALLBACK_MODEL=moonshot-v1-8k-vision-preview
```

## iOS app configuration

The app reads these values from `Info.plist`:

- `SUPABASE_URL`
- `SUPABASE_ANON_KEY`
- `SUPABASE_FUNCTION_NAME`

They are already configured in `project.yml` for this repository.
