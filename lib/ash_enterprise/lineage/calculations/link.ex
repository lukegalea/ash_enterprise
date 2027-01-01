defmodule AshEnterprise.Lineage.Calculations.Link do
  @moduledoc """
  A run's link outside the application, from a configured template
  (`AshEnterprise.Lineage.Links`): `template: :signoz_trace_url` or
  `template: :glitchtip_issue_url`. Nil when the template is not configured or
  the run lacks a value it needs.
  """

  use Ash.Resource.Calculation

  alias AshEnterprise.Lineage.Links

  @impl true
  def init(opts) do
    if is_atom(opts[:template]),
      do: {:ok, opts},
      else: {:error, "template must be the key of an observability link"}
  end

  @impl true
  def load(_query, _opts, _context), do: [:correlation_id, :trace_id]

  @impl true
  def calculate(records, opts, _context), do: Enum.map(records, &Links.url(opts[:template], &1))
end
