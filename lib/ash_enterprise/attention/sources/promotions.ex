defmodule AshEnterprise.Attention.Sources.Promotions do
  @moduledoc """
  What a promotion slot asks a person to look at, as far as the reader may
  read it (`AshEnterprise.Promotion.AttentionEntry`, ADR 0092 / ADR 0102).

  A residual `unknown` that reached the slot's attention route is an open
  entry naming the request and the target (`agent.gate`'s `gate review`). A
  promote or rollback of a DMN gate table is an open entry naming the
  confirmed table's digest and the file the landing PR changes. An entry's
  stored `state` is the state the item is computed from; a state this source
  does not know is blocked, never calmer.
  """
  @behaviour AshEnterprise.Attention.Source

  use Gettext, backend: AshEnterpriseWeb.Gettext

  import Ash.Expr
  require Ash.Query

  alias AshEnterprise.Attention.{Item, Scale}
  alias AshEnterprise.Promotion.{AgentGate, AttentionEntry}
  alias AshEnterprise.Surfaces

  @impl true
  def name, do: :promotion

  @impl true
  def modes, do: [:unacked, :all]

  @impl true
  def admits?(_actor), do: true

  @impl true
  def labels, do: []

  @impl true
  def query(mode, opts) do
    AttentionEntry
    |> Ash.Query.for_read(:read, %{}, opts)
    |> in_mode(mode)
    |> Ash.Query.calculate(:attention_rank, :integer, rank())
    |> Ash.Query.sort([
      {calc(^rank(), type: :integer), :asc},
      {:raised_at, :desc},
      {:id, :asc}
    ])
  end

  defp in_mode(query, :all), do: query
  defp in_mode(query, :unacked), do: Ash.Query.filter(query, state == :open)

  # 0 critical, 1 warning, 2 caution.
  defp rank do
    expr(
      cond do
        severity == :critical -> 0
        severity == :warning -> 1
        true -> 2
      end
    )
  end

  @impl true
  def item(entry, actor, labelled?) do
    %Item{
      id: "promotion:#{entry.id}",
      source: :promotion,
      severity: Scale.severity(entry.calculations[:attention_rank]),
      state: state(entry),
      title: if(labelled?, do: title(entry)),
      href: if(labelled?, do: href(actor)),
      at: entry.raised_at
    }
  end

  defp state(%{state: state}) when state in [:open, :acknowledged, :resolved, :shelved],
    do: state

  defp state(_other), do: :blocked

  defp title(%{kind: :residual_unknown} = entry) do
    gettext(
      "Gate review: an unknown call needs a person (%{target}, request %{request})",
      target: entry.target || "gate review",
      request: entry.request_id
    )
  end

  defp title(%{kind: :landing} = entry) do
    gettext(
      "Cut the landing PR for the confirmed gate table %{digest} at %{path}",
      digest: entry.digest || "unknown",
      path: entry.path || AgentGate.gate_path()
    )
  end

  defp title(%{kind: :rollback} = entry) do
    gettext(
      "Reopen the previous gate table %{digest} by landing PR at %{path}",
      digest: entry.digest || "unknown",
      path: entry.path || AgentGate.gate_path()
    )
  end

  defp title(entry) do
    gettext("A promotion slot needs a person (%{kind})", kind: inspect(entry.kind))
  end

  @impl true
  def href(actor) do
    surface = Surfaces.fetch!(:promotions)
    if Surfaces.open?(surface, actor), do: surface.path, else: nil
  end

  @impl true
  def unread_title,
    do:
      gettext(
        "Promotion attention entries could not be read. Whether a slot needs a person is not known."
      )

  @impl true
  def more_title(bound),
    do: gettext("More promotion entries are open than the %{count} listed.", count: bound)
end
