Workflows in this directory follow the CCG Labs quality baseline:

- Every workflow declares a top-level `permissions:` block.
- Every `uses:` is pinned to a full commit SHA, never a tag.
- Never set AWS_SECRET_ACCESS_KEY or AWS_ACCESS_KEY_ID here; use OIDC.
