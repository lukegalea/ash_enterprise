defmodule TestTimings do
  @moduledoc """
  An ExUnit formatter that records how long each test file took, for CI's
  timing-balanced shards (`scripts/test_shard.exs`).

  This is a per-host copy: take this file into your test support, rename the
  module to your host's namespace, and wire it in `test/test_helper.exs` —
  see README.md beside this file for the wiring, and vendorpm-keystone's
  `test/support/test_timings.ex` + `test/test_helper.exs` (formatters block)
  for a live example.

  The host's `test_helper.exs` adds it beside the CLI formatter only when
  `TEST_TIMINGS_OUT` names a file (hosts usually rename the var; the module
  reads it in `init/1` because ExUnit formatters take no per-formatter opts).
  When the suite finishes it writes a JSON object there, mapping each test
  file's path (relative to the project root) to the seconds it costs a leg. A
  file holding several modules sums them.

  What a module costs depends on how it runs:

    * sync: the wall clock between its module starting and finishing. Sync
      modules run one at a time, so that is what the leg spends.
    * async: the sum of its tests' own times divided by `max_cases`. Async
      modules overlap, so their wall clock counts every neighbour's time too;
      weighing them by wall clock made the first balanced run's legs range
      from 194s to 430s against a planned ~366s each. When the suite
      finishes, a leg's async weights are scaled so they sum to the measured
      async phase (`times_us.async`). That phase's wall clock includes a
      per-leg overhead (test files still loading, module setup) on top of the
      summed weights; the scale spreads that overhead over the leg's async
      files, so the leg's weights sum to its wall clock.
  """

  # Scale used when a leg's async phase is too short to calibrate against.
  @default_async_scale 1.21
  # Shortest async phase (seconds) that is calibrated against.
  @min_async_seconds 5
  # Calibrated scales are clamped to this range.
  @scale_range {1.0, 2.5}

  use GenServer

  @impl true
  def init(_opts) do
    {:ok,
     %{
       out: System.get_env("TEST_TIMINGS_OUT"),
       started: %{},
       seconds: %{},
       async_seconds: %{}
     }}
  end

  @impl true
  def handle_cast({:module_started, %ExUnit.TestModule{name: name}}, state) do
    {:noreply, put_in(state.started[name], System.monotonic_time(:millisecond))}
  end

  def handle_cast({:module_finished, %ExUnit.TestModule{name: name, file: file} = module}, state) do
    case Map.pop(state.started, name) do
      {nil, _started} ->
        {:noreply, state}

      {start, started} ->
        path = Path.relative_to(file, File.cwd!())

        state =
          if async?(module) do
            seconds = test_seconds(module) / max(ExUnit.configuration()[:max_cases] || 1, 1)
            async_seconds = Map.update(state.async_seconds, path, seconds, &(&1 + seconds))
            %{state | async_seconds: async_seconds}
          else
            seconds = max((System.monotonic_time(:millisecond) - start) / 1000, 0)

            %{state | seconds: Map.update(state.seconds, path, seconds, &(&1 + seconds))}
          end

        {:noreply, %{state | started: started}}
    end
  end

  def handle_cast({:suite_finished, times}, %{out: out} = state) when is_binary(out) do
    async_sum = state.async_seconds |> Map.values() |> Enum.sum() |> Kernel.*(1.0)
    scale = async_scale(times[:async], async_sum)
    sync_sum = state.seconds |> Map.values() |> Enum.sum() |> Kernel.*(1.0)

    IO.puts(
      :stderr,
      "[timings] async_wall=#{Float.round((times[:async] || 0) / 1_000_000, 1)}s " <>
        "sync_wall=#{Float.round(sync_sum, 1)}s " <>
        "sum_async_weights=#{Float.round(async_sum, 1)}s scale=#{Float.round(scale, 2)}"
    )

    scaled = Map.new(state.async_seconds, fn {path, seconds} -> {path, seconds * scale} end)

    state.seconds
    |> Map.merge(scaled, fn _path, sync, async -> sync + async end)
    |> Map.new(fn {path, seconds} -> {path, Float.round(seconds, 1)} end)
    |> then(fn rounded ->
      File.mkdir_p!(Path.dirname(out))
      File.write!(out, JSON.encode!(rounded))
    end)

    {:noreply, state}
  end

  def handle_cast(_event, state), do: {:noreply, state}

  defp async_scale(async_us, async_sum)
       when is_integer(async_us) and async_sum >= @min_async_seconds do
    {low, high} = @scale_range

    (async_us / 1_000_000 / async_sum)
    |> min(high)
    |> max(low)
  end

  defp async_scale(_async_us, _async_sum), do: @default_async_scale

  # Every test in a module carries the module's `async` tag.
  defp async?(%ExUnit.TestModule{tags: tags, tests: tests}) do
    Enum.all?(tests, fn test -> test.tags.async end) and tags.async
  end

  defp test_seconds(%ExUnit.TestModule{tests: tests}) do
    Enum.reduce(tests, 0, &((&1.time || 0) + &2)) / 1_000_000
  end
end