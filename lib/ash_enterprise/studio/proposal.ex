defmodule AshEnterprise.Studio.Proposal do
  @moduledoc """
  A studio session's artifacts put to a reviewer. The `AshStudio.Proposal` fragment on
  the platform base, in table `studio_proposals`.

  ## Who reaches it

    * **Reviewers, by a role grant.** Organization-owned: a role granting the
      privilege at `:global` reaches every proposal of the tenant. That is how a
      reviewer is defined; nothing else makes one.
    * **Its submitter reads their own** (`AshEnterprise.Studio.Checks.OwnProposal`),
      with no role.
    * **Submitting is self-service** (ADR 0052): `submit_mine` finds the session through
      `Session.mine` and each artifact through `Artifact.mine` as the actor, then writes
      the proposal and moves the artifacts and the session to `proposed` in one
      transaction (`AshEnterprise.Studio.Actions.Submit`).
    * **Deciding is human-only** (ADR 0059): `approve` and `reject` are a person's own
      acts. Who may approve what (every artifact publishable by the approver, the
      tenant's approval posture) is decided where the decision is made, in C1 task 6.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Studio,
    ownership: :organization_owned,
    tenant?: true,
    lifecycle?: false,
    archival?: false,
    self_service: [:submit_mine],
    human_only: [:approve, :reject],
    extra_grants: [AshEnterprise.Studio.Checks.OwnProposal],
    fragments: [AshStudio.Proposal]

  postgres do
    table "studio_proposals"
    repo AshEnterprise.Repo

    references do
      reference :session, on_delete: :restrict
    end

    custom_indexes do
      index [:session_id]
      index [:status, :inserted_at]
    end
  end

  relationships do
    belongs_to :session, AshEnterprise.Studio.Session do
      define_attribute? false
      public? true
      description "The session whose artifacts are proposed."
    end
  end

  actions do
    action :submit_mine, :struct do
      description "Propose artifacts of one of the actor's own active sessions."
      constraints instance_of: __MODULE__
      transaction? true

      argument :session_id, :uuid,
        allow_nil?: false,
        description: "The session (the actor's own)."

      argument :title, :string, allow_nil?: false, description: "What the proposal is, in a line."
      argument :summary, :string, description: "What it changes and why, for the reviewer."

      argument :artifact_ids, {:array, :uuid},
        allow_nil?: false,
        description: "The session's drafts to propose."

      run AshEnterprise.Studio.Actions.Submit
    end
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    keep(:checks,
      because: "check names, outcomes and findings about artifacts' structure; no records"
    )

    keep(:evidence,
      because:
        "structural diffs and findings of the proposed artifacts (surface specs, decision and process graphs); no records"
    )
  end
end
