defmodule AshEnterprise.Promotion.AttentionEntry do
  @moduledoc """
  One thing a promotion slot asks a person to look at — the record behind the
  promotion source of `AshEnterprise.Attention` (ADR 0092, ADR 0102), in
  table `promotion_attention_entries`.

  Attention is a read model: an item is computed from a record with a state,
  never stored on the item itself. The promotion loop has two such records:

    * **`:residual_unknown`** — an ask at a slot that reached the slot's
      residual route and could not be answered (`agent.gate`'s
      `%{"kind" => "attention", "target" => "gate review"}`). The ask stays
      `unknown` (I9); the entry names the slot, request and target.
    * **`:landing`** / **`:rollback`** — a person promoted (or rolled back) a
      DMN gate table candidate. Activation for this slot is still the file's
      own landing PR: the entry names the confirmed table's digest and the
      file to change (`priv/decisions/agent_gate_rules.dmn`). Nothing writes
      the file here.

  Tenantless and unowned (`tenant?: false`, `ownership: :none`), like the
  slot, candidate, shadow run and seam row it belongs with: a slot describes
  the software this host serves, not one tenant's world. `raise` is machinery
  only (`authorize?: false` from the slot's hooks and residual route); reads
  go through the grant union and the tenant boundary every platform resource
  carries.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Promotion,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    machinery_only: [:raise]

  postgres do
    table "promotion_attention_entries"
    repo AshEnterprise.Repo

    references do
      reference :slot, on_delete: :restrict
      reference :candidate, on_delete: :restrict
    end

    custom_indexes do
      index [:state]
      index [:kind]
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :kind, :atom do
      allow_nil? false
      public? true

      constraints one_of: [:residual_unknown, :landing, :rollback]

      description "Why the entry asks for a person: an unknown ask, a table to land, or a previous table to reopen."
    end

    attribute :severity, :atom do
      allow_nil? false
      public? true
      default :warning
      constraints one_of: [:critical, :warning, :caution]
      description "How soon someone should look (ADR 0092)."
    end

    attribute :state, :atom do
      allow_nil? false
      public? true
      default :open

      constraints one_of: [:open, :acknowledged, :resolved, :shelved]

      description "The record's state the attention item is computed from."
    end

    attribute :slot_id, :uuid do
      public? true

      description "The slot the entry belongs to; nil when the slot was not opened when the unknown routed."
    end

    attribute :slot_key, :string do
      public? true
      description "The slot's key at the time of the entry."
    end

    attribute :candidate_id, :uuid do
      public? true
      description "The candidate the entry names, when one was promoted, rolled back or serving."
    end

    attribute :request_id, :uuid do
      public? true
      description "The unknown ask's request id, for a residual entry."
    end

    attribute :target, :string do
      public? true
      description "The residual route's target, such as \"gate review\"."
    end

    attribute :digest, :string do
      public? true
      description "The candidate artifact's content hash, for a landing or rollback entry."
    end

    attribute :path, :string do
      public? true
      description "The file the landing or rollback PR changes."
    end

    create_timestamp :raised_at, public?: true
  end

  relationships do
    belongs_to :slot, AshEnterprise.Promotion.Slot do
      public? true
      define_attribute? false
      description "The slot the entry belongs to."
    end

    belongs_to :candidate, AshEnterprise.Promotion.Candidate do
      public? true
      define_attribute? false
      description "The candidate the entry names, when one is named."
    end
  end

  actions do
    defaults [:read]

    create :raise do
      description "Machinery raises an attention entry — an unknown ask, or a table to land by PR."

      accept [
        :kind,
        :severity,
        :state,
        :slot_id,
        :slot_key,
        :candidate_id,
        :request_id,
        :target,
        :digest,
        :path
      ]
    end
  end
end
