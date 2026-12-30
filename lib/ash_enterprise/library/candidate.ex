defmodule AshEnterprise.Library.Candidate do
  @moduledoc """
  A version the reader may put forward, as the Library's nominate page lists it (ADR 0100):
  worked out from the artifact registry for the person asking
  (`AshEnterprise.Library.Candidates`), never stored.

    * `read`: the published versions of each type that may be offered, newest first.
    * `not_offered`: the types that may not, each with its reason.
    * `nominate`: puts one forward. The exact reference is read from the version, so nobody
      types a content hash. The nomination is written as the person asking, which is where the
      right to nominate and every rule are checked. `nominatable` only says whether to offer it.

  Self-service (ADR 0052): reading a row and asking for a nomination need nothing more than
  being a person. Each version is read, and the nomination authorized, on its own resource.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Library,
    data_layer: Ash.DataLayer.Simple,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    self_service: [:read, :not_offered, :nominate]

  alias AshEnterprise.Library.{Candidates, NominateCandidate}

  policies do
    default_access_type :strict
  end

  attributes do
    attribute :id, :string do
      primary_key? true
      allow_nil? false
      public? true
    end

    attribute :type_label, :string, public?: true
    attribute :key, :string, public?: true
    attribute :version, :string, public?: true
    attribute :content_hash, :string, public?: true

    attribute :published_at, :utc_datetime_usec do
      public? true
      description "When the version was last changed: for a published one, when it was published."
    end

    attribute :nominatable, :boolean do
      public? true
      description "Whether the reader may be offered to nominate it."
    end

    attribute :why_not, :string do
      public? true
      description "Why no version of this type can be offered, in the reader's language."
    end
  end

  actions do
    read :read do
      primary? true
      prepare {Candidates, of: :versions}
    end

    read :not_offered do
      prepare {Candidates, of: :other_types}
    end

    action :nominate do
      description "Put a version forward for others to use, for a second person to review."
      argument :record_id, :string, allow_nil?: false
      argument :purpose, :string, allow_nil?: false
      argument :positive_case, :string, allow_nil?: false
      argument :negative_case, :string, allow_nil?: false
      run NominateCandidate
    end
  end
end
