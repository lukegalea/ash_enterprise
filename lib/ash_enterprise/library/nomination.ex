defmodule AshEnterprise.Library.Nomination do
  @moduledoc """
  One exact version put forward for others to use, and what a second person said about it
  (ADR 0100): the `AshPlatform.Library.Nomination` fragment on the platform base, in table
  `library_nominations`.

    * **The right to nominate** is `create` on this resource, and the right to review is
      `write` on it, both through the grant union.
    * **`review` is a person's act** (`human_only`, ADR 0059). An agent acting for a person may
      nominate; the nomination is then that person's.
    * **Nobody reviews their own.** That is refused in the action, not by a policy: who
      nominated is on the row, and a policy check never queries.
    * **Which types** may be nominated is `AshEnterprise.Library.Versions`' to say. The others
      are refused by name, each with its reason.

  Both acts look the version up again as the person acting, and refuse one whose content or
  dependencies changed. The row holds references and never the artifact.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Library,
    ownership: :organization_owned,
    lifecycle?: false,
    archival?: false,
    human_only: [:review],
    fragments: [AshPlatform.Library.Nomination]

  alias AshEnterprise.Library.Calculations.{MayAct, Person}

  postgres do
    table "library_nominations"
    repo AshEnterprise.Repo

    custom_indexes do
      index [:organization_id, :state]
    end
  end

  library_nomination do
    resolver(AshEnterprise.Library.Versions)
  end

  validations do
    validate AshEnterprise.Library.Validations.OfferableType, on: [:create]
  end

  actions do
    action :make_offer do
      description "Offer the version an accepted nomination names, as the person asking."
      argument :record_id, :uuid, allow_nil?: false
      run AshEnterprise.Library.OfferNominated
    end
  end

  relationships do
    has_one :offer, AshEnterprise.Library.Offer do
      public? true
      description "The offer made from it, if there is one: a nomination is offered at most once."
    end
  end

  calculations do
    # For the queue page: what to show and which buttons to offer. The acts check for themselves.
    calculate :reviewable, :boolean, {MayAct, act: :review} do
      public? true

      description "Whether the reader may be offered to review it: it waits, and is not their own."
    end

    calculate :offerable, :boolean, {MayAct, act: :offer} do
      public? true
      description "Whether the reader may be offered to offer it: accepted, and not offered yet."
    end

    calculate :nominated_by, :string, {Person, by: :nominated_by_id}, public?: true
    calculate :reviewed_by, :string, {Person, by: :reviewed_by_id}, public?: true
  end

  # ADR 0032: how these columns may leave production in a copy (greenmask.yml).
  greenmask do
    # Written by a person, who may name one.
    transform(:purpose, :replace, value: "SYNTHETIC: when to use it")
    transform(:positive_case, :replace, value: "SYNTHETIC: a case that shows it working")
    transform(:negative_case, :replace, value: "SYNTHETIC: a case where it must not be used")
    transform(:review_note, :replace, value: "SYNTHETIC: a review note")

    keep(:dependencies,
      because:
        "references to versions: each one's type, key, version and content hash, no person's data"
    )
  end
end
