defmodule AshEnterprise.Promotion.Candidate do
  @moduledoc """
  One versioned implementation proposed to a slot — the `AshPromotion.Candidate`
  fragment instantiated on the platform base, in table `promotion_candidates`.

  Every act on a candidate is driven by the slot's own acts or by machinery
  (`machinery_only`): `propose` and `verify` by the proposing pipeline, the status
  transitions by the slot's swaps, which the package runs inside its own transaction
  with authorization off. Nothing here is a person's act; the person decides on the
  slot (`promote`, `rollback`) and on the linked proposal.

  `content_hash` is this host's own column: the artifact registry names a version's
  content digest by attribute, and the candidate's digest lives inside the `artifact`
  map, so `propose` stamps it out. The candidate is the artifact registry's
  `:promotion_candidate` type (`AshEnterprise.Artifacts`), diffed by
  `AshEnterprise.Promotion.Differ`.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Promotion,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    machinery_only: [
      :propose,
      :verify,
      :build_shadow,
      :promote,
      :demote,
      :rollback,
      :purge,
      :withdraw,
      :keep_document
    ],
    extra_extensions: [AshAgent.Effects],
    fragments: [AshPromotion.Candidate]

  # The package's own host wiring: its validations and the host differ read
  # inserted_at (newest shadow run first), beside the platform's created_on.
  attributes do
    create_timestamp :inserted_at, public?: true
    update_timestamp :updated_at, public?: true
  end

  postgres do
    table "promotion_candidates"
    repo AshEnterprise.Repo

    references do
      reference :slot, on_delete: :restrict
    end
  end

  relationships do
    belongs_to :slot, AshEnterprise.Promotion.Slot do
      public? true
      define_attribute? false
      description "The slot this candidate is proposed to."
    end
  end

  attributes do
    attribute :content_hash, :string do
      public? true

      description "The artifact's content hash, stamped at propose; the artifact registry's own column."
    end
  end

  changes do
    change AshEnterprise.Promotion.Changes.StampContentHash, on: [:create]
  end

  actions do
    update :keep_document do
      description """
      Machinery: put the exact text behind `content_hash` on a candidate whose artifact
      names only a repository path, so that it still prepares once the file changes. Any
      other text is refused.
      """

      accept []
      require_atomic? false

      argument :xml, :string do
        allow_nil? false
        constraints trim?: false
      end

      change AshEnterprise.Promotion.Changes.KeepDocument
    end
  end

  effects do
    # Machinery proposes and verifies (ADR 0096: learners propose; a person decides
    # on the proposal and the slot, never here).
    action :propose,
      kind: :execute,
      destructive?: false,
      open_world?: false,
      approval: :none,
      intent: :propose

    action :verify,
      kind: :execute,
      destructive?: false,
      open_world?: false,
      approval: :none,
      intent: :test
  end
end
