defmodule AshEnterprise.Studio.Artifact do
  @moduledoc """
  One artifact drafted in a studio session: a surface spec, or a decision or process
  draft held in its own library. The `AshStudio.Artifact` fragment on the platform base,
  in table `studio_artifacts`.

  ## What this resource adds

    * **The session's owner owns it.** User-owned; `draft` stamps the actor. Not
      owner-only: a reviewer reaches the artifacts of a proposal by a role grant, as
      they reach the proposal (the transcript stays with the session, which is).
    * **Self-service** (ADR 0052). Drafting into one's own session and reading one's
      own artifacts are self-service. `AshStudio.Validations.SessionOpen` reads the
      session **as the actor**: a session that is not theirs is "no such session", and
      one that is not `active` (its goal not approved) or past its envelope is refused.
      Revising and discarding go through `revise_mine` and `discard_mine`
      (`AshEnterprise.Studio.Actions.ActOnOwn`).
    * **`draft_locked`.** The fragment's identity, `(type, key)` unique among `draft`
      and `proposed` rows of a tenant, as a partial unique index
      (`identity_wheres_to_sql`): one holder per key, decided by the database.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Studio,
    ownership: :user_owned,
    tenant?: true,
    lifecycle?: false,
    archival?: false,
    self_service: [:draft, :read, :mine, :revise_mine, :discard_mine],
    fragments: [AshStudio.Artifact]

  postgres do
    table "studio_artifacts"
    repo AshEnterprise.Repo

    identity_wheres_to_sql draft_locked: "status IN ('draft', 'proposed')"

    references do
      reference :session, on_delete: :restrict
    end

    custom_indexes do
      index [:session_id]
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
    belongs_to :session, AshEnterprise.Studio.Session do
      define_attribute? false
      public? true
      description "The session that drafted it."
    end
  end

  actions do
    read :mine do
      description "The actor's own artifacts, newest first."
      filter expr(owner_id == ^actor(:id) and owner_type == :user)
      prepare build(sort: [inserted_at: :desc])
    end

    action :revise_mine, :struct do
      description "Record a new version of one of the actor's own drafts."
      constraints instance_of: __MODULE__

      argument :record_id, :uuid,
        allow_nil?: false,
        description: "The artifact (the actor's own)."

      argument :draft_ref, :uuid,
        description: "The library's draft row, for a decision or process."

      argument :spec, :string, description: "A surface's canonical spec."

      argument :fingerprint, :string,
        allow_nil?: false,
        description: ~S|The drafted content's fingerprint, "sha256:<hex>".|

      argument :refs, {:array, :map}, description: "What the content names in the host."

      run {AshEnterprise.Studio.Actions.ActOnOwn, update: :revise}
    end

    action :discard_mine, :struct do
      description "Give up one of the actor's own drafts."
      constraints instance_of: __MODULE__

      argument :record_id, :uuid,
        allow_nil?: false,
        description: "The artifact (the actor's own)."

      run {AshEnterprise.Studio.Actions.ActOnOwn, update: :discard}
    end
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    keep(:refs,
      because:
        "the names of host resources, fields, actions and decisions an artifact reads; no records"
    )
  end
end
