defmodule AshEnterprise.Lineage.Query do
  @moduledoc """
  The lineage graph walked from one thing: a run (an operation, by its
  correlation id), a job or a dataset. Bounded, and it says so when it stops.

      Query.walk(actor: actor, tenant: tenant, focus: {:run, correlation_id})
      #=> {:ok, %{focus: ..., nodes: [...], edges: [...], gaps: [...], bounds: ..., cut?: false, status: :complete}}

    * **Seed.** A run gives its job runs in the order they started, each job
      with the datasets that job run read and wrote. A job gives the datasets
      its latest job runs in the window touched. A dataset gives the jobs in
      the window that read or write it. No focus gives the window's jobs, as
      `AshEnterprise.Lineage.Graph` does, and nothing is walked from them.
    * **Walk.** Breadth first from the seeded jobs: a job's upstream are the
      window's jobs that write what it reads, its downstream those that read
      what it writes. Depth 4 and 100 nodes by default (`:max_depth`,
      `:max_nodes`). Reaching either bound sets `cut?` and adds a `:cut` gap
      that says where it stopped.
    * **Gaps.** What could not be found out is part of the answer, never left
      out: a run or a job that is not kept (never recorded, or past the
      14-day window, `AshEnterprise.Lineage.Retention`) is a node of its own,
      unresolved, with a `:not_recorded` gap; so is a dataset read by a kept
      job that nothing recorded in the window writes. A read that fails is
      `{:error, reason}`, never an empty graph.
    * **Time.** `:as_of` is the instant read at: job runs that started after
      it are not walked, and the window (`:window`, a
      `AshEnterprise.Lineage.Window` id, the whole retention by default) ends
      there.

  Every read runs as the actor in their tenant, under their grants: a reader
  who may not read lineage finds the focus not kept, and no name of the
  tenant's jobs or datasets. With no tenant nothing is read.
  """

  require Ash.Query

  alias AshEnterprise.Lineage
  alias AshEnterprise.Lineage.{Graph, Job, JobRun, Window}
  alias AshEnterprise.Security.ActorContext

  @max_depth 4
  @max_nodes 100
  # The window's jobs a walk may step to, newest first.
  @pool 1000
  @job_runs_per_job 20

  @type focus :: {:run, String.t()} | {:job, String.t()} | {:dataset, String.t(), String.t()}

  @type walk_node :: %{
          id: String.t(),
          kind: :run | :job | :dataset | :gap,
          label: String.t(),
          state: :running | :complete | :failed | nil,
          at: DateTime.t() | nil,
          unresolved: boolean(),
          gap: :not_recorded | nil,
          job_id: String.t() | nil,
          run_id: String.t() | nil
        }

  @type edge :: %{from: String.t(), to: String.t(), kind: :step | :input | :output}

  @type gap :: %{
          kind: :unreadable | :not_recorded | :cut,
          detail: String.t(),
          of: String.t() | nil
        }

  @type t :: %{
          focus: focus() | nil,
          nodes: [walk_node()],
          edges: [edge()],
          gaps: [gap()],
          bounds: %{
            max_depth: pos_integer(),
            max_nodes: pos_integer(),
            depth: non_neg_integer(),
            node_count: non_neg_integer()
          },
          cut?: boolean(),
          status: :complete | :incomplete | :failed
        }

  @doc """
  Walks the graph. Options: `:actor`, `:tenant`, `:focus` (nil for the
  window's jobs), `:max_depth` (4), `:max_nodes` (100), `:as_of`, `:window`
  (`"fortnight"`).
  """
  @spec walk(keyword()) :: {:ok, t()} | {:error, term()}
  def walk(opts) do
    focus = opts[:focus]
    as_of = opts[:as_of]
    since = Window.since(Keyword.get(opts, :window, "fortnight"), as_of || DateTime.utc_now())

    walk = %{
      nodes: %{},
      order: [],
      edges: [],
      gaps: [],
      count: 0,
      depth: 0,
      cut?: false,
      max_depth: Keyword.get(opts, :max_depth, @max_depth),
      max_nodes: Keyword.get(opts, :max_nodes, @max_nodes)
    }

    # Always one tenant: the lineage resources are `global?` multitenant, so a
    # read with no tenant would be every tenant's.
    case opts[:tenant] || ActorContext.tenant(opts[:actor]) do
      nil ->
        {:ok, finish(no_tenant(walk, focus), focus, [])}

      tenant ->
        ash = [actor: opts[:actor], tenant: tenant]

        with {:ok, pool} <- pool(since, as_of, ash),
             {:ok, walk, frontier} <- seed(focus, walk, pool, since, as_of, ash) do
          visited = MapSet.new(frontier, & &1.id)

          walk
          |> pool_cut(pool)
          |> expand(frontier, visited, pool, 0)
          |> finish(focus, pool)
          |> then(&{:ok, &1})
        end
    end
  end

  # --- seeds ---------------------------------------------------------------------

  defp seed(nil, walk, pool, _since, _as_of, _ash) do
    walk = Enum.reduce(pool, walk, &put_job(&2, pool_node(&1.job), &1.ins, &1.outs))
    {:ok, walk, []}
  end

  defp seed({:run, id}, walk, _pool, _since, as_of, ash) do
    case Lineage.get_run(id, ash ++ [not_found_error?: false, load: [:state, :label, :job_runs]]) do
      {:ok, nil} ->
        {:ok,
         missing(
           walk,
           "run:" <> id,
           "A run that is not kept",
           "No run is kept for this operation: it was never recorded, or it is past the 14-day lineage window."
         ), []}

      {:ok, run} ->
        run_id = "run:" <> run.id

        walk =
          put_node(walk, %{
            blank(run_id, :run, run.label)
            | state: run.state,
              at: run.first_event_at,
              run_id: run.id
          })

        job_runs =
          run.job_runs
          |> Enum.filter(&started_by?(&1, as_of))
          |> Enum.sort_by(& &1.started_at, DateTime)

        walk =
          Enum.reduce(job_runs, walk, fn job_run, walk ->
            node = job_run_node(job_run)

            walk
            |> put_job(node, labels(job_run.inputs), labels(job_run.outputs))
            |> put_edge(run_id, node.id, :step)
          end)

        frontier =
          job_runs
          |> Enum.group_by(& &1.job_id)
          |> Enum.map(fn {job_id, runs} ->
            %{
              id: job_id,
              ins: runs |> Enum.flat_map(&labels(&1.inputs)) |> MapSet.new(),
              outs: runs |> Enum.flat_map(&labels(&1.outputs)) |> MapSet.new()
            }
          end)

        {:ok, walk, frontier}

      {:error, error} ->
        {:error, error}
    end
  end

  defp seed({:job, id}, walk, _pool, since, as_of, ash) do
    with {:ok, %Job{} = job} <- Ash.get(Job, id, ash ++ [not_found_error?: false]),
         {:ok, job_runs} <- job_runs(job, since, as_of, ash) do
      {ins, outs} =
        case job_runs do
          [] when is_nil(as_of) ->
            {labels(job.inputs), labels(job.outputs)}

          runs ->
            {Enum.flat_map(runs, &labels(&1.inputs)), Enum.flat_map(runs, &labels(&1.outputs))}
        end

      walk = put_job(walk, pool_node(job), ins, outs)
      {:ok, walk, [%{id: job.id, ins: MapSet.new(ins), outs: MapSet.new(outs)}]}
    else
      {:ok, nil} ->
        {:ok,
         missing(
           walk,
           "job:" <> id,
           "A job that is not kept",
           "No job is kept with this id: it was never recorded, or it is past the 14-day lineage window."
         ), []}

      {:error, error} ->
        {:error, error}
    end
  end

  defp seed({:dataset, namespace, name}, walk, pool, _since, _as_of, _ash) do
    label = namespace <> "/" <> name
    touching = Enum.filter(pool, &(label in &1.ins or label in &1.outs))

    walk =
      case touching do
        [] ->
          walk
          |> put_node(%{dataset_node(label) | unresolved: true, gap: :not_recorded})
          |> add_gap(
            :not_recorded,
            "dataset:" <> label,
            "Nothing recorded in this window reads or writes #{label}."
          )

        _jobs ->
          walk = put_node(walk, dataset_node(label))
          Enum.reduce(touching, walk, &put_job(&2, pool_node(&1.job), &1.ins, &1.outs))
      end

    {:ok, walk, Enum.map(touching, &Map.take(&1, [:id, :ins, :outs]))}
  end

  defp missing(walk, id, label, detail) do
    walk
    |> put_node(%{blank(id, :gap, label) | unresolved: true, gap: :not_recorded})
    |> add_gap(:not_recorded, id, detail)
  end

  defp no_tenant(walk, nil), do: walk

  defp no_tenant(walk, focus) do
    id = focus_id(focus)

    walk
    |> put_node(%{blank(id, :gap, "Nothing can be read") | unresolved: true, gap: :not_recorded})
    |> add_gap(:not_recorded, nil, "No organization is set, so nothing can be read.")
  end

  # --- the walk --------------------------------------------------------------------

  defp expand(walk, [], _visited, _pool, _depth), do: walk
  defp expand(%{cut?: true} = walk, _frontier, _visited, _pool, _depth), do: walk

  defp expand(walk, frontier, visited, pool, depth) do
    neighbours =
      pool
      |> Enum.reject(&MapSet.member?(visited, &1.id))
      |> Enum.filter(fn entry -> Enum.any?(frontier, &linked?(&1, entry)) end)
      |> Enum.sort_by(& &1.job.label)

    cond do
      neighbours == [] ->
        walk

      depth >= walk.max_depth ->
        %{walk | cut?: true}

      true ->
        walk = %{walk | depth: depth + 1}
        walk = Enum.reduce(neighbours, walk, &put_job(&2, pool_node(&1.job), &1.ins, &1.outs))
        visited = Enum.reduce(neighbours, visited, &MapSet.put(&2, &1.id))
        expand(walk, neighbours, visited, pool, depth + 1)
    end
  end

  # Upstream writes what it reads; downstream reads what it writes.
  defp linked?(a, b),
    do: not MapSet.disjoint?(a.ins, b.outs) or not MapSet.disjoint?(a.outs, b.ins)

  # A pool that reached its bound may leave out a neighbour: that is a cut too.
  defp pool_cut(walk, pool) when length(pool) >= @pool, do: %{walk | cut?: true}
  defp pool_cut(walk, _pool), do: walk

  # --- building ----------------------------------------------------------------------

  defp put_job(walk, node, ins, outs) do
    walk = put_node(walk, node)

    walk =
      Enum.reduce(ins, walk, fn label, walk ->
        walk |> put_node(dataset_node(label)) |> put_edge("dataset:" <> label, node.id, :input)
      end)

    Enum.reduce(outs, walk, fn label, walk ->
      walk |> put_node(dataset_node(label)) |> put_edge(node.id, "dataset:" <> label, :output)
    end)
  end

  defp put_node(%{cut?: true} = walk, _node), do: walk

  defp put_node(walk, node) do
    cond do
      Map.has_key?(walk.nodes, node.id) ->
        walk

      walk.count >= walk.max_nodes ->
        %{walk | cut?: true}

      true ->
        %{
          walk
          | nodes: Map.put(walk.nodes, node.id, node),
            order: [node.id | walk.order],
            count: walk.count + 1
        }
    end
  end

  defp put_edge(walk, from, to, kind) do
    if Map.has_key?(walk.nodes, from) and Map.has_key?(walk.nodes, to),
      do: %{walk | edges: [%{from: from, to: to, kind: kind} | walk.edges]},
      else: walk
  end

  defp add_gap(walk, kind, of, detail),
    do: %{walk | gaps: [%{kind: kind, detail: detail, of: of} | walk.gaps]}

  defp blank(id, kind, label) do
    %{
      id: id,
      kind: kind,
      label: label,
      state: nil,
      at: nil,
      unresolved: false,
      gap: nil,
      job_id: nil,
      run_id: nil
    }
  end

  defp pool_node(%Job{} = job) do
    %{
      blank("job:" <> job.id, :job, job.label)
      | state: job.last_state,
        at: job.last_run_at,
        job_id: job.id
    }
  end

  defp job_run_node(%JobRun{} = job_run) do
    %{
      blank("job:" <> job_run.job_id, :job, JobRun.label(job_run))
      | state: job_run.state,
        at: job_run.started_at,
        job_id: job_run.job_id,
        run_id: job_run.lineage_run_id
    }
  end

  defp dataset_node(label), do: blank("dataset:" <> label, :dataset, label)

  # --- finishing ----------------------------------------------------------------------

  defp finish(walk, focus, pool) do
    walk = unwritten(walk, pool)
    focus_id = focus_id(focus)

    gaps =
      Enum.reverse(walk.gaps) ++
        if walk.cut? do
          [
            %{
              kind: :cut,
              of: nil,
              detail:
                "Stopped at depth #{walk.depth} of #{walk.max_depth} and #{walk.count} of #{walk.max_nodes} nodes."
            }
          ]
        else
          []
        end

    nodes =
      walk.order
      |> Enum.reverse()
      |> Enum.map(&Map.fetch!(walk.nodes, &1))
      |> Enum.sort_by(&{rank(&1, focus_id), &1.label})

    %{
      focus: focus,
      nodes: nodes,
      edges: walk.edges |> Enum.reverse() |> Enum.uniq_by(&{&1.from, &1.to}),
      gaps: gaps,
      bounds: %{
        max_depth: walk.max_depth,
        max_nodes: walk.max_nodes,
        depth: walk.depth,
        node_count: walk.count
      },
      cut?: walk.cut?,
      status: if(gaps == [], do: :complete, else: :incomplete)
    }
  end

  # A dataset a kept job reads, that nothing recorded in the window writes.
  defp unwritten(walk, pool) do
    written =
      pool
      |> Enum.flat_map(&MapSet.to_list(&1.outs))
      |> Enum.map(&("dataset:" <> &1))
      |> MapSet.new()
      |> MapSet.union(MapSet.new(for %{kind: :output, to: to} <- walk.edges, do: to))

    read = for %{kind: :input, from: from} <- walk.edges, uniq: true, do: from

    read
    |> Enum.reject(&MapSet.member?(written, &1))
    |> Enum.sort()
    |> Enum.reduce(walk, fn id, walk ->
      node = Map.fetch!(walk.nodes, id)

      %{walk | nodes: Map.put(walk.nodes, id, %{node | unresolved: true, gap: :not_recorded})}
      |> add_gap(:not_recorded, id, "Nothing recorded in this window writes #{node.label}.")
    end)
  end

  defp rank(%{id: id}, id), do: 0
  defp rank(%{kind: :run}, _focus), do: 1
  defp rank(%{kind: :job}, _focus), do: 2
  defp rank(%{kind: :dataset}, _focus), do: 3
  defp rank(_gap, _focus), do: 4

  defp focus_id({:run, id}), do: "run:" <> id
  defp focus_id({:job, id}), do: "job:" <> id
  defp focus_id({:dataset, namespace, name}), do: "dataset:" <> namespace <> "/" <> name
  defp focus_id(nil), do: nil

  # --- reads -------------------------------------------------------------------------

  # The window's jobs. At an instant, only those that had started a run by then.
  defp pool(since, as_of, ash) do
    Job
    |> Ash.Query.filter(last_run_at >= ^since)
    |> then(fn query ->
      if as_of,
        do: Ash.Query.filter(query, exists(job_runs, started_at <= ^as_of)),
        else: query
    end)
    |> Ash.Query.sort(last_run_at: :desc)
    |> Ash.Query.limit(@pool)
    |> Ash.read(ash)
    |> case do
      {:ok, jobs} ->
        {:ok,
         Enum.map(jobs, fn job ->
           %{
             id: job.id,
             job: job,
             ins: MapSet.new(labels(job.inputs)),
             outs: MapSet.new(labels(job.outputs))
           }
         end)}

      {:error, error} ->
        {:error, error}
    end
  end

  defp job_runs(job, since, as_of, ash) do
    job_id = job.id

    JobRun
    |> Ash.Query.filter(job_id == ^job_id and last_event_at >= ^since)
    |> then(fn query ->
      if as_of, do: Ash.Query.filter(query, started_at <= ^as_of), else: query
    end)
    |> Ash.Query.sort(last_event_at: :desc)
    |> Ash.Query.limit(@job_runs_per_job)
    |> Ash.read(ash)
  end

  defp started_by?(_job_run, nil), do: true
  defp started_by?(job_run, as_of), do: DateTime.compare(job_run.started_at, as_of) != :gt

  defp labels(datasets) when is_list(datasets) do
    for dataset <- datasets, dataset?(dataset), uniq: true, do: Graph.dataset_label(dataset)
  end

  defp labels(_none), do: []

  defp dataset?(%{"namespace" => namespace, "name" => name}),
    do: is_binary(namespace) and is_binary(name)

  defp dataset?(%{namespace: namespace, name: name}), do: is_binary(namespace) and is_binary(name)
  defp dataset?(_other), do: false
end
