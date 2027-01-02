defmodule AshEnterprise.Process.Version do
  @moduledoc """
  A version of a process or a decision this organization may run, and whether new cases run it
  now (`AshEnterpriseWeb.A2ui.VersionsUI`).

  Publishing a version does not put it in use where the organization follows a platform
  baseline or has chosen a version before. This lists what there is to choose: its own published
  versions, the platform's, and the one in use whatever its state. `use_version` puts one in
  use. There is no table: the rows are worked out when they are read
  (`AshEnterprise.Process.Preparations.Versions`) and "in use" is what
  `AshEnterprise.Process.Resolver.runs/3` answers, which is what a start asks.

  ## The id says what the reader saw

  `<kind>.<definition id>.<mark>`, where the mark (`mark/2`) names what ran when the row was
  read. A button sends nothing but the row's id, so this is how the write knows what the person
  was looking at when they confirmed, and refuses when it is no longer so.

  ## Who may do what

  Self-service (ADR 0052): neither action gives anything of its own. The organization's versions
  are read as the reader, and a key whose version in use they may not read is left out, so a
  list never says "not in use" about the whole of one. `use_version` runs
  `AshEnterprise.Process.Binding.use_version` as the person, whose grants on `Binding` decide;
  `offered?` only leaves the button out for somebody they would refuse.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Process,
    data_layer: Ash.DataLayer.Simple,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    self_service: [:read, :use_version]

  alias AshEnterprise.Process.{Binding, Calculations, Preparations}

  # A read that is refused says so: an empty list would say there are no versions.
  policies do
    default_access_type :strict
  end

  attributes do
    attribute :id, :string do
      primary_key? true
      allow_nil? false
      public? true
    end

    attribute :kind, :atom do
      allow_nil? false
      public? true
      constraints one_of: [:process, :decision]
    end

    attribute :definition_id, :uuid, allow_nil?: false, public?: true
    attribute :key, :string, allow_nil?: false, public?: true
    attribute :version, :integer, allow_nil?: false, public?: true

    attribute :source, :atom do
      allow_nil? false
      public? true
      constraints one_of: [:organization, :platform]
      description "Whose version it is: the organization's own, or the platform's."
    end

    attribute :state, :atom do
      allow_nil? false
      public? true
      constraints one_of: [:in_use, :not_in_use_but_newer, :not_in_use]

      description "Whether new cases use it. A newer one not in use was published after the " <>
                    "one that is, and waits for a person to choose it."
    end

    attribute :published_at, :utc_datetime_usec do
      public? true
      description "Nil for a version that is in use and no longer published."
    end

    attribute :offered?, :boolean do
      allow_nil? false
      default false
      public? true
      description "Whether the reader is offered to put it in use."
    end

    attribute :position, :integer do
      allow_nil? false
      public? true
      description "Its place in the list: by kind and key, the newest first."
    end
  end

  calculations do
    calculate :published_on,
              :string,
              {AshEnterprise.Platform.Calculations.LocalStamp, field: :published_at} do
      public? true
    end

    calculate :whose_version, :string, Calculations.WhoseVersion do
      public? true
      description "The version and whose it is, in the reader's words."
    end

    calculate :what_it_does, :string, Calculations.WhatUsingItDoes do
      public? true

      description "What putting it in use changes, in the reader's words. Nil where it is not offered."
    end
  end

  actions do
    read :read do
      primary? true
      description "The versions this organization may run, and which one it runs."
      prepare Preparations.Versions
    end

    action :use_version, :struct do
      description "Puts a version in use for new cases, as the person."
      constraints instance_of: Binding

      argument :record_id, :string do
        allow_nil? false
        description "The row's id, which also says what was in use when it was read."
      end

      run fn input, context ->
        opts = [actor: context.actor, tenant: context.tenant, authorize?: true]

        with {:ok, kind, id, seen} <- __MODULE__.parse(input.arguments.record_id) do
          Binding.use_version(kind, id, seen, opts)
        end
      end
    end
  end

  @doc """
  What runs for a key, as an id carries it: the definition, and whether a Binding holds it or
  the key follows the newest.
  """
  @spec mark(struct() | nil, struct() | nil) :: String.t()
  def mark(%Binding{target_id: id}, _runs), do: held(id)
  def mark(nil, %{id: id}), do: "follows:" <> id
  def mark(nil, nil), do: "none"

  @doc "The mark of a definition a Binding holds."
  @spec held(String.t()) :: String.t()
  def held(id), do: "held:" <> id

  @doc "The id of the row of a definition, read while `mark` ran."
  @spec id(:process | :decision, Ash.UUID.t(), String.t()) :: String.t()
  def id(kind, definition_id, mark), do: Enum.join([kind, definition_id, mark], ".")

  @doc "What an id says: the kind, the definition and the mark."
  @spec parse(String.t()) ::
          {:ok, :process | :decision, Ash.UUID.t(), String.t()} | {:error, Ash.Error.t()}
  def parse(id) do
    with [kind, definition_id, seen] when kind in ["process", "decision"] <-
           String.split(id, ".", parts: 3),
         {:ok, definition_id} <- Ecto.UUID.cast(definition_id) do
      {:ok, String.to_existing_atom(kind), definition_id, seen}
    else
      _malformed ->
        {:error,
         Ash.Error.to_error_class(Ash.Error.Query.NotFound.exception(resource: __MODULE__))}
    end
  end
end
