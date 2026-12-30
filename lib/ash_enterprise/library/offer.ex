defmodule AshEnterprise.Library.Offer do
  @moduledoc """
  A reviewed version, recommended for others to use until somebody withdraws it (ADR 0100):
  the `AshPlatform.Library.Offer` fragment on the platform base, in table `library_offers`.

    * **The right to offer** is `create` on this resource, with `read` on the nomination. The
      right to withdraw is `write` on it. Both are a person's acts (`human_only`, ADR 0059).
    * The one who nominated may make the offer: a second person has already accepted it.
    * A nomination is offered at most once, by a unique index.

  **An offer grants nothing.** Reading one does not let anyone read or run the version it
  names. After a withdrawal it leaves `available`, and `read` still shows it with the reason.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Library,
    ownership: :organization_owned,
    lifecycle?: false,
    archival?: false,
    human_only: [:offer, :withdraw],
    fragments: [AshPlatform.Library.Offer]

  postgres do
    table "library_offers"
    repo AshEnterprise.Repo

    references do
      reference :nomination, on_delete: :restrict
    end

    custom_indexes do
      index [:organization_id, :state]
    end
  end

  library_offer do
    nomination(AshEnterprise.Library.Nomination)
  end

  relationships do
    belongs_to :nomination, AshEnterprise.Library.Nomination do
      public? true
      allow_nil? false
      define_attribute? false
      description "The accepted nomination this offers: when to use the version, and when not."
    end
  end

  calculations do
    calculate :offered_dependencies,
              {:array, :map},
              AshEnterprise.Library.Calculations.OfferedDependencies do
      public? true

      description """
      The dependencies that are themselves on offer, as the reader may see. A version may be
      offered when what it uses is not.
      """
    end
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    # Written by a person, who may name one.
    transform(:withdrawal_reason, :replace, value: "SYNTHETIC: why it was withdrawn")

    keep(:dependencies,
      because:
        "references to versions: each one's type, key, version and content hash, no person's data"
    )
  end
end
