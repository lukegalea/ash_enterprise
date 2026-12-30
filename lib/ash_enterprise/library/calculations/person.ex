defmodule AshEnterprise.Library.Calculations.Person do
  @moduledoc """
  Who did something, from the id in `by:`: their email when the reader may read that person,
  "a person" when not (`AshEnterprise.Provenance.Labels`), and nil when nobody has.
  """

  use Ash.Resource.Calculation

  alias AshEnterprise.Explore
  alias AshEnterprise.Provenance.Labels
  alias AshEnterprise.Security.ActorContext

  @impl true
  def load(_query, [by: id], _context), do: [id]

  @impl true
  def calculate(records, [by: id], context) do
    tenant = context.tenant || ActorContext.tenant(context.actor)
    reader = %{actor: context.actor, tenant: tenant, cache: %{}}

    # A surface is read in a task, which has no locale of its own: the reader carries it.
    labels =
      Gettext.with_locale(AshEnterpriseWeb.Gettext, Explore.Labels.locale(context.actor), fn ->
        records
        |> Enum.map(&Map.fetch!(&1, id))
        |> Enum.uniq()
        |> Map.new(&{&1, label(&1, reader)})
      end)

    Enum.map(records, &labels[Map.fetch!(&1, id)])
  end

  defp label(id, reader) do
    case Labels.user_label(id, reader) do
      {:ok, label} -> label
      :not_recorded -> nil
    end
  end
end
