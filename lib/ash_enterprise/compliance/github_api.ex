defmodule AshEnterprise.Compliance.GithubApi do
  @moduledoc """
  GitHub's declared operations (`AshOperations`, ADR 0063) for the repository-settings
  producer: one generic action and one code interface per operation, the REST API's
  OpenAPI document vendored and pinned by sha-256, and
  `AshEnterprise.Compliance.GithubApi.Transport` as GitHub's only HTTP client.

  The spec is pinned at `github/rest-api-description` commit
  `9fa2dcfc65b70d865e03c3b78d9a188d1cba4230` (2026-12-09, the `main` descriptions build
  that carries the rulesets). To re-pin: replace the file, read the diff against these
  declarations, and move `spec_sha256` in the same change
  (`docs/runbooks/provider-operations.md`).

  | Operation | What it reads |
  |---|---|
  | `get_repository` | One repository, for its default branch |
  | `list_branch_rules` | The rules every ruleset applies to one branch |
  | `get_repository_ruleset` | One repository ruleset, for its bypass actors |
  | `get_organization_ruleset` | One organisation ruleset, for its bypass actors |
  | `get_branch_protection` | A branch's classic branch protection (`404`: none) |

  Reads only. Every operation is a `get` and so idempotent: a 5xx or a timeout retries
  inside the transport, and a `429` honours `Retry-After` (`AshOperations.Retry`). No
  parameter carries a credential: the token belongs to the transport, a runtime secret
  read on every call. Errors come back typed (`AshOperations.Error`): the caller branches
  on `reason` — `:not_found` on `get_branch_protection` means no classic protection — and
  never on a status it parsed out of a body.

  A gateway, not a store: `Ash.DataLayer.Simple` with the platform's machinery off
  (`policies?: false`), like the ontology overlay. The evidence sweep is trusted
  machinery; what it records, the runner authorizes.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Compliance,
    data_layer: Ash.DataLayer.Simple,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    lineage?: false,
    policies?: false,
    extensions: [AshOperations]

  # Generic actions only and no rows, but the platform's system attributes are still
  # fields, which trips Ash's primary-key check for stored resources.
  resource do
    require_primary_key? false
  end

  operations do
    provider :github
    transport AshEnterprise.Compliance.GithubApi.Transport
    spec "priv/vendor/github/openapi.json"
    spec_sha256 "3569161757f7f0d7d106438b17f07e118885349f0311cf608a287dacae69fd98"

    operation :get_repository, :get, "/repos/{owner}/{repo}" do
      description "One repository, for its default branch."
      param :owner, :string, in: :path
      param :repo, :string, in: :path
    end

    operation :list_branch_rules, :get, "/repos/{owner}/{repo}/rules/branches/{branch}" do
      description "The rules every ruleset applies to one branch."
      param :owner, :string, in: :path
      param :repo, :string, in: :path
      param :branch, :string, in: :path
    end

    operation :get_repository_ruleset, :get, "/repos/{owner}/{repo}/rulesets/{ruleset_id}" do
      description "One repository ruleset, for its bypass actors and enforcement."
      param :owner, :string, in: :path
      param :repo, :string, in: :path
      param :ruleset_id, :integer, in: :path
    end

    operation :get_organization_ruleset, :get, "/orgs/{org}/rulesets/{ruleset_id}" do
      description "One organisation ruleset, for its bypass actors and enforcement."
      param :org, :string, in: :path
      param :ruleset_id, :integer, in: :path
    end

    operation :get_branch_protection,
              :get,
              "/repos/{owner}/{repo}/branches/{branch}/protection" do
      description "One branch's classic branch protection; `404` means there is none."
      param :owner, :string, in: :path
      param :repo, :string, in: :path
      param :branch, :string, in: :path
    end
  end
end
