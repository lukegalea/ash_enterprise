defmodule AshEnterprise.Studio do
  @moduledoc """
  The in-app studio (C1): a person and the studio agent draft declarative artifacts — a
  surface, a decision, a process — in a session, and a reviewer publishes them through a
  proposal.

  The resources instantiate the `ash_studio` package's fragments on the platform base
  (`AshEnterprise.Platform.Resource`, `fragments:`), as `AshEnterprise.Execution.Run`
  instantiates `AshAgent.Run`. The package brings the attributes and the state
  transitions; this host brings tenancy, ownership, the policy set and its exceptions.

    * `AshEnterprise.Studio.Session` — one person's goal, its envelope and its spend.
      Owner-only (`AshEnterprise.Security.Privilege.owner_only?/1`): a tenant
      Administrator does not read another member's session.
    * `AshEnterprise.Studio.Artifact` — one artifact drafted in a session, and the
      `draft_locked` identity: one holder per `(type, key)` among drafts and proposals.
    * `AshEnterprise.Studio.Proposal` — a session's artifacts put to a reviewer.
      Organization-owned: a reviewer reaches it by a role grant; its submitter reads
      their own (`AshEnterprise.Studio.Checks.OwnProposal`).
    * `AshEnterprise.Studio.PublishedSurface` — a surface a merged proposal published,
      shown to its audience (`AshEnterprise.Studio.Checks.SurfaceAudience`).

  A person acts on their own rows through self-service generic actions (`*_mine`,
  ADR 0052, the `Canonical.Task.complete_mine` shape): each finds the row through
  `:mine` as the actor, then runs the fragment's update. Approving a goal and closing a
  session are `human_only` (ADR 0059).
  """

  use Ash.Domain, otp_app: :ash_enterprise

  resources do
    resource AshEnterprise.Studio.Session do
      define :open_studio_session, action: :open
      define :my_studio_sessions, action: :mine
    end

    resource AshEnterprise.Studio.Artifact do
      define :draft_studio_artifact, action: :draft
    end

    resource AshEnterprise.Studio.Proposal
    resource AshEnterprise.Studio.PublishedSurface
  end
end
