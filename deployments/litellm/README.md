## Additional Setup

### env
Required keys in `overlays/<env>/.env` (fed into the `litellm-secrets` secret):

| Key | Purpose |
| --- | --- |
| `LITELLM_MASTER_KEY` | API/admin key |
| `SALT_KEY` | Hashes UI user passwords; encrypts stored key values |
| `UI_USERNAME` | Admin dashboard login username |
| `UI_PASSWORD` | Admin dashboard login password |
| `DATABASE_URL` | Postgres connection string |
| `LLAMA_API_KEY_RYZEN`, `LLAMA_API_KEY_FRAMEWORK` | Endpoint per llama.cpp server, full URL e.g. `http://host:port/v1` |
| `LLAMA_API_BASE_RYZEN`, `LLAMA_API_BASE_FRAMEWORK` | Endpoint per llama.cpp server, full URL e.g. `http://host:port/v1` |
| `GITHUB_COPILOT_TOKEN` | Copilot access token (mounted as `access-token`) |

The `LLAMA_*` vars are referenced by UI-added llama.cpp models via
`os.environ/...`, keeping endpoints/keys in `.env` rather than the DB.

Generate the key-like secrets once:

```sh
echo "sk-$(openssl rand -hex 32)"   # LITELLM_MASTER_KEY
echo "sk-$(openssl rand -hex 32)"   # SALT_KEY (any random hex string works)
```

> Do not rotate `SALT_KEY` after first deploy — changing it invalidates all
> stored password hashes.
