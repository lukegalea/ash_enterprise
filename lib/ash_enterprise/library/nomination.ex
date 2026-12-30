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
