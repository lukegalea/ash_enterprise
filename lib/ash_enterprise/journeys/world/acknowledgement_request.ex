defmodule AshEnterprise.Journeys.World.AcknowledgementRequest do
  @moduledoc """
  The request behind `{:acknowledgement, name}`
  (`AshEnterprise.Journeys.World.Acknowledgement`), bound so a journey can check
  where the request itself stands, not only the person's row on it.
  """

  @behaviour AshEnterprise.Journeys.World.Record

  alias AshEnterprise.Journeys.World.Acknowledgement

  @impl true
  def prepare!(_context), do: :ok

  @impl true
  def seed!(name, context), do: Acknowledgement.ask!(name, context)
end
