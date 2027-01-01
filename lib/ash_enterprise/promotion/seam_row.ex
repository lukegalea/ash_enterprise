defmodule AshEnterprise.Promotion.SeamRow do
  @moduledoc """
  One recorded ask on the seam — the `AshPromotion.SeamRow` fragment instantiated on
  the platform base, in table `promotion_seam_rows`.

  The journal is machinery end to end: the ask path writes each row with
  authorization off inside its own transaction, the shadow lane is attached by the
  replay (`attach_shadow`), and the trim sweep deletes the oldest rows beyond the
  journal cap (`trim`). A row's `seq` comes from the rows already stored, whoever
  writes it (`AshEnterprise.Promotion.Changes.NumberSeamRow`). The rows carry requests,
  results, epochs and latencies — case-shaped facts, never a metric label.

  Provenance: a row answers "why did this value count" through
  `AshEnterprise.Provenance.Explainers.PromotionAsk`, which wraps the package's
  `AshPromotion.Explain`.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Promotion,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    machinery_only: [:record, :attach_shadow, :trim],
    fragments: [AshPromotion.SeamRow]

  # The package's own host wiring: its validations and the host differ read
  # inserted_at (newest shadow run first), beside the platform's created_on.
  attributes do
    create_timestamp :inserted_at, public?: true
    update_timestamp :updated_at, public?: true
  end

  changes do
    change AshEnterprise.Promotion.Changes.NumberSeamRow, on: [:create]
  end

  postgres do
    table "promotion_seam_rows"
    repo AshEnterprise.Repo

    references do
      reference :slot, on_delete: :restrict
      reference :candidate, on_delete: :restrict
    end

    custom_indexes do
      index [:slot_id, :epoch, :seq]
      index [:candidate_id]
    end
  end

  relationships do
    belongs_to :slot, AshEnterprise.Promotion.Slot do
      public? true
      define_attribute? false
      description "The slot the ask was served at."
    end

    belongs_to :candidate, AshEnterprise.Promotion.Candidate do
      public? true
      define_attribute? false
      description "The candidate that served the ask; nil once its row was released."
    end
  end
end
