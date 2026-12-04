---
name: rwx-vault-link
description: Use when someone asks for a link to an RWX vault, or when handing a person a UI step on a vault (add a GitHub App or secret). Builds the vault's deep link from the CLI's JSON output.
---

# RWX vault deep link

`rwx vaults show --json` returns no URL, so build it:

```
https://cloud.rwx.com/<organization_slug>/vaults/<ID>/secrets
```

- `ID`: `rwx vaults show <vault> --json | jq -r .ID`
- `organization_slug`: `rwx whoami --json | jq -r .organization_slug`

Use the token of the organization that owns the vault. `rwx whoami --json` also returns the user's email; extract only the slug.

The pattern comes from a URL copied from the RWX UI, not from documented API, and only the `/secrets` page is confirmed. If it fails, give the vault list: https://cloud.rwx.com/mint/deep_link/vaults
