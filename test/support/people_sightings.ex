defmodule AshEnterprise.Test.PeopleSightings do
  @moduledoc """
  A `AshEnterprise.Mdm.People.SightingSource` for tests: returns whatever the test put
  under `{__MODULE__, tenant}` in `:persistent_term`, so a test that configures it must
  run `async: false` and erase its term on exit.
  """
  @behaviour AshEnterprise.Mdm.People.SightingSource

  @impl true
  def sightings(tenant), do: :persistent_term.get({__MODULE__, tenant}, [])

  @doc "Uses `sightings` for `tenant` until the test exits."
  def put!(tenant, sightings) do
    :persistent_term.put({__MODULE__, tenant}, sightings)
    ExUnit.Callbacks.on_exit(fn -> :persistent_term.erase({__MODULE__, tenant}) end)
  end
end
