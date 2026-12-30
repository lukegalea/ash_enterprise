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

  alias AshEnterprise.Library.Calculations.{
    MayAct,
    OfferedDependencies,
    Person,
    Uses,
    VersionLink
  }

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
              OfferedDependencies do
      public? true

      description """
      The dependencies that are themselves on offer, as the reader may see. A version may be
      offered when what it uses is not.
      """
    end

    # For the Library page. What the nomination says is read under the nomination's own policies.
    calculate :purpose, :string, expr(nomination.purpose), public?: true
    calculate :positive_case, :string, expr(nomination.positive_case), public?: true
    calculate :negative_case, :string, expr(nomination.negative_case), public?: true
    calculate :review_note, :string, expr(nomination.review_note), public?: true
    calculate :nominated_by_id, :uuid, expr(nomination.nominated_by_id)
    calculate :reviewed_by_id, :uuid, expr(nomination.reviewed_by_id)

    calculate :nominated_by, :string, {Person, by: :nominated_by_id}, public?: true
    calculate :reviewed_by, :string, {Person, by: :reviewed_by_id}, public?: true
    calculate :offered_by, :string, {Person, by: :offered_by_id}, public?: true
    calculate :withdrawn_by, :string, {Person, by: :withdrawn_by_id}, public?: true

    calculate :uses, :string, Uses do
      public? true
      description "What the version uses, a line each, and which of it is on offer too."
    end

    calculate :version_href, :string, {VersionLink, say: :href} do
      public? true
      description "The version's own page, when the reader may read the version."
    end

    calculate :version_link_label, :string, {VersionLink, say: :label}, public?: true
    calculate :access_note, :string, {VersionLink, say: :note}, public?: true

    calculate :access_known, :boolean, expr(true) do
      public? true
      description "True of every offer: a page draws the note once an offer is open, not before."
    end

    calculate :withdrawable, :boolean, {MayAct, act: :withdraw} do
      public? true
      description "Whether the reader may be offered to withdraw it. The act checks for itself."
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
