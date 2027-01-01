defmodule AshEnterprise.Lineage.GraphSource do
  @moduledoc """
  The lineage walk (`AshEnterprise.Lineage.Query`) as a `:graph` component's
  source: what a run, a job or a dataset read and wrote, and where it came
  from.

      component :graph, :lineage do
        source AshEnterprise.Lineage.GraphSource
        context :focus   # over AshEnterprise.Lineage.Focus
      end

  The context's value is a node key (`run:<uuid>`, `job:<uuid>`,
  `dataset:<namespace>/<name>`), so choosing a node walks from it. A key that
  names nothing walks the window's jobs. A node that could not be resolved (a
  run or a job that is not kept, a dataset nothing
  recorded writes) is drawn unresolved, never left out. A walk that was cut is drawn with one more
  unresolved node, `gap:cut`, whose label says where it stopped. A job's node links to its page on
  the Lineage app. A read that fails is unreadable, never an empty graph.

  It has no world of its own (no `worlds?/0`): in a non-live world the graph is
  not asked, and its pane says it could not be read.
  """

  @behaviour AshA2ui.Graph.Source

  alias AshEnterprise.Lineage.{Focus, Query}

  @impl true
  def graph(%{contexts: contexts}, opts) do
    walk =
      Query.walk(
        actor: opts[:actor],
        tenant: opts[:tenant],
        focus: Focus.parse(contexts[:focus]),
        as_of: opts[:as_of]
      )

    case walk do
      {:ok, walk} ->
        nodes = Enum.map(walk.nodes, &graph_node/1) ++ cut(walk.gaps)
        {:ok, %{nodes: nodes, edges: Enum.map(walk.edges, &edge/1)}}

      {:error, _reason} ->
        {:error, :unreadable}
    end
  end

  def graph(_context, _opts), do: {:error, :no_focus}

  defp graph_node(%{kind: :job} = node) do
    %{
      id: node.id,
      label: node.label,
      kind: :job,
      tone: tone(node.state),
      assurance: nil,
      unresolved: node.unresolved,
      href: "/app/lineage?ctx%5Bjob%5D=" <> URI.encode_www_form(node.job_id)
    }
  end

  defp graph_node(node) do
    %{
      id: node.id,
      label: node.label,
      kind: node.kind,
      tone: tone(node.state),
      assurance: nil,
      unresolved: node.unresolved
    }
  end

  # Where the walk stopped, in words: a node of its own, so it is drawn and written.
  defp cut(gaps) do
    for %{kind: :cut, detail: detail} <- Enum.take(gaps, -1) do
      %{id: "gap:cut", label: detail, kind: :gap, tone: nil, assurance: nil, unresolved: true}
    end
  end

  defp edge(edge),
    do: %{from: edge.from, to: edge.to, kind: edge.kind, observed: true, label: nil}

  defp tone(:failed), do: :danger
  defp tone(:running), do: :info
  defp tone(:complete), do: :success
  defp tone(_none), do: nil
end
