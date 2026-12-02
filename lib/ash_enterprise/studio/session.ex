defmodule AshEnterprise.Studio.Session do
  @moduledoc """
  One person's studio session: the goal the studio agent proposed, the envelope that
  bounds it, and what it has spent. The `AshStudio.Session` fragment on the platform
  base, in table `studio_sessions`; the fragment brings the attributes and the
  lifecycle (`drafting_goal -> active -> proposed -> closed`).

  ## What this resource adds

    * **Owner-only.** User-owned, and listed in
      `AshEnterprise.Security.Privilege.owner_only?/1`: grantable at `:basic` and no
      wider, so a tenant Administrator reads their own sessions and nobody else's. A
      session is the subject of the studio agent's runs; its transcript is sealed to
      its owner, and reviewers see a proposal, never the session (C1 design §5.1).
    * **Self-service** (ADR 0052). Opening a session and reading one's own are
      self-service. The updates are reached through generic actions that find the
      session through `:mine` as the actor and then run the fragment's update
      (`AshEnterprise.Studio.Actions.ActOnOwn`): `propose_goal_mine`,
      `approve_goal_mine` and `close_mine`.
    * **Human-only** (ADR 0059). Approving a goal and closing a session are a person's
      own acts: no bypass reaches them.
    * **Ownership stamping.** `open` stamps the actor as the owner.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Studio,
    ownership: :user_owned,
    tenant?: true,
    lifecycle?: false,
    archival?: false,
    self_service: [:open, :read, :mine, :propose_goal_mine, :approve_goal_mine, :close_mine],
    human_only: [:approve_goal, :close, :approve_goal_mine, :close_mine],
    fragments: [AshStudio.Session]

  postgres do
    table "studio_sessions"
    repo AshEnterprise.Repo

    custom_indexes do
      index [:owner_id, :inserted_at]
    end
  end

  changes do
    change set_attribute(:owner_id, actor(:id)), on: [:create]
    change set_attribute(:owner_type, :user), on: [:create]
    change set_attribute(:owning_user_id, actor(:id)), on: [:create]
    change set_attribute(:owning_business_unit_id, actor(:owning_business_unit_id)), on: [:create]
  end

  relationships do
    has_many :artifacts, AshEnterprise.Studio.Artifact do
      public? true
      description "What the session drafted."
    end

    has_many :proposals, AshEnterprise.Studio.Proposal do
      public? true
      description "The proposals its artifacts went out in."
    end
  end

  actions do
    read :mine do
      description "The actor's own sessions, most recent first."
      filter expr(owner_id == ^actor(:id) and owner_type == :user)
      prepare build(sort: [inserted_at: :desc])
    end

    action :propose_goal_mine, :struct do
      description "Propose the goal and envelope of one of the actor's own sessions."
      constraints instance_of: __MODULE__

      argument :record_id, :uuid, allow_nil?: false, description: "The session (the actor's own)."
      argument :goal, :string, allow_nil?: false, description: "The goal, in the person's words."

      argument :envelope, :map,
        allow_nil?: false,
        description: "What the goal may spend (`AshStudio.Envelope`)."

      run {AshEnterprise.Studio.Actions.ActOnOwn, update: :propose_goal}
    end

    action :approve_goal_mine, :struct do
      description "Approve the proposed goal of one of the actor's own sessions, by its digest."
      constraints instance_of: __MODULE__

      argument :record_id, :uuid, allow_nil?: false, description: "The session (the actor's own)."

      argument :goal_digest, :string,
        allow_nil?: false,
        description: "`AshStudio.Goal.digest/2` of the goal and envelope shown."

      run {AshEnterprise.Studio.Actions.ActOnOwn, update: :approve_goal}
    end

    action :close_mine, :struct do
      description "Close one of the actor's own sessions."
      constraints instance_of: __MODULE__

      argument :record_id, :uuid, allow_nil?: false, description: "The session (the actor's own)."

      run {AshEnterprise.Studio.Actions.ActOnOwn, update: :close}
    end
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    keep(:envelope,
      because:
        "the session's budget: turn, token and artifact counts and an expiry, no personal data"
    )

    keep(:spent, because: "turn and token counts, no personal data")
  end
end
