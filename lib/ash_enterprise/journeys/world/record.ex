defmodule AshEnterprise.Journeys.World.Record do
  @moduledoc """
  One kind of record a journey's world can bind (`AshEnterprise.Journeys.World`), as
  `{kind, name}`. The record is made through the production actions a person or the
  system would use, never by writing its table, so a figure shows a state the
  application can reach.
  """

  @typedoc "The seeded organization: its id, its administrator and its root business unit."
  @type context :: %{
          tenant: Ash.UUID.t(),
          admin: Ash.Resource.record(),
          root: Ash.Resource.record() | map()
        }

  @doc "Runs once, after every binding is seeded: the roles the journey's persona needs."
  @callback prepare!(context()) :: any()

  @doc "Makes the record a journey calls `name`."
  @callback seed!(name :: String.t(), context()) :: Ash.Resource.record()
end
