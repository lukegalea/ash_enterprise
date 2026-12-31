defmodule AshEnterprise.Library do
  @moduledoc """
  The Library (ADR 0100): exact versions of what this application keeps, put forward by one
  person, checked by another and then offered for others to use, until somebody withdraws them.

    * `AshEnterprise.Library.Nomination`: one version put forward, and what the reviewer said.
    * `AshEnterprise.Library.Offer`: a reviewed version, recommended until withdrawn.
    * `AshEnterprise.Library.Versions`: looks up the version a reference names, in the artifact
      registry (`AshEnterprise.Artifacts`), as the person acting. It says which types may be
      offered: decisions and agent versions, so far.

    * `AshEnterprise.Library.Candidate`: the versions the reader may put forward, worked out for
      the nominate page and never stored.

  The records, their states and their checks are `AshPlatform.Library`'s. This domain supplies
  the tables, tenancy, grants and the lookup.

  **An offer grants nothing.** It is a recommendation: whether somebody may read or run the
  version it names is decided by that version's own policies. Nothing here runs, installs or
  activates anything, and withdrawing an offer does not touch work that already uses the version.

  Each act emits a signal of `AshPlatform.Library.Signals`, inside its transaction. Nothing
  listens yet.
  """

  use Ash.Domain,
    otp_app: :ash_enterprise

  resources do
    resource AshEnterprise.Library.Nomination do
      define :nominate, action: :nominate
      define :review_nomination, action: :review, args: [:outcome]
      define :get_nomination, action: :read, get_by: [:id]
      define :list_nominations, action: :read
      define :offer_nominated, action: :make_offer, args: [:record_id]
    end

    resource AshEnterprise.Library.Offer do
      define :offer, action: :offer, args: [:nomination_id]
      define :withdraw_offer, action: :withdraw, args: [:withdrawal_reason]
      define :get_offer, action: :read, get_by: [:id]
      define :list_available_offers, action: :available
    end

    resource AshEnterprise.Library.Candidate do
      define :list_candidates, action: :read
      define :list_not_offered, action: :not_offered
      define :nominate_candidate, action: :nominate, args: [:record_id]
    end
  end
end
