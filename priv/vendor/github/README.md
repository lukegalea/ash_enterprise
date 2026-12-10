# GitHub REST API OpenAPI document (vendored)

`openapi.json` is GitHub's own description, vendored from
[`github/rest-api-description`](https://github.com/github/rest-api-description) at commit
`9fa2dcfc65b70d865e03c3b78d9a188d1cba4230` (the `main` descriptions build of 2026-12-09,
which carries the rulesets). It is MIT-licensed by GitHub.

`AshEnterprise.Compliance.GithubApi` pins it by sha-256 (`spec_sha256`), and compilation
fails when the file and the pin disagree or when a declared operation is not in the
document.

## Re-pinning

1. Replace `openapi.json` with the document at the new commit, and record the commit here.
2. Review the diff against the declarations in `github_api.ex`.
3. Re-check each operation, then move the pin:

   ```bash
   sha256sum priv/vendor/github/openapi.json
   ```

Never update the pin alone: the pin exists so a change to the document is read before it
is accepted.
