defmodule AshEnterprise.Forecast.Backtest do
  @moduledoc """
  Rolling-origin replay (ADR 0098, F1): for each cutoff, issue the run from
  information at or before it only, then attach the observation once the
  window has closed. Nothing is fitted on the future.

  The report is the slice's gate: per cutoff, the baseline's Brier score, the
  observed rate against the predicted interval, and whether the run
  abstained. The summary keeps the two things a claim must not hide — the
  abstention rate and the coverage fraction over the runs that answered.
  """

  alias AshEnterprise.Forecast.{ForecastRun, ForecastSpec, Runner}

  @doc """
  Replays `cutoffs` for `spec`.

  Returns `{:ok, %{spec:, cutoffs:, rows:, summary:}}` where each row is one
  issued run and its review, with its metrics.
  """
  @spec replay(ForecastSpec.t(), [DateTime.t()], keyword()) :: {:ok, map()}
  def replay(%ForecastSpec{} = spec, cutoffs, opts \\ []) do
    tenant = Keyword.fetch!(opts, :tenant)
    actor = Keyword.get(opts, :actor)

    rows =
      Enum.map(cutoffs, fn cutoff ->
        run = Runner.issue(spec, cutoff, tenant: tenant, actor: actor)

        {:ok, review} =
          Runner.review(run, tenant: tenant, actor: actor, observed_at: Runner.window_end(run))

        %{cutoff: cutoff, run: run, review: review, metrics: metrics(run, review)}
      end)

    {:ok, %{spec: spec, cutoffs: length(cutoffs), rows: rows, summary: summary(rows)}}
  end

  @doc """
  One run's metrics against its review.

  `brier` is the mean squared error over the subjects whose outcome is
  observed (`completed` is 1; `terminated` and `still_open` are 0;
  `not_observed` is excluded, never counted as zero). `covered?` is whether
  the observed rate falls inside the run's stated interval — a check on the
  interval's *nominal* claim, not a calibration.
  """
  @spec metrics(ForecastRun.t(), AshEnterprise.Forecast.ForecastReview.t()) :: map()
  def metrics(%ForecastRun{result: nil} = run, review) do
    %{
      abstained?: true,
      abstention: run.abstention,
      observed_count: observed_count(review),
      brier: nil,
      covered?: nil,
      observed_rate: nil
    }
  end

  def metrics(%ForecastRun{result: result} = _run, review) do
    per_subject = Map.get(result, "per_subject", [])
    completed = MapSet.new(Map.get(review.outcomes, "completed", []))
    not_observed = MapSet.new(Map.get(review.outcomes, "not_observed", []))

    observed =
      Enum.reject(per_subject, fn subject ->
        MapSet.member?(not_observed, subject["instance_id"])
      end)

    brier = brier(observed, completed)

    observed_rate = rate(review)
    interval = Map.get(result, "interval", %{})

    covered? =
      cond do
        observed_rate == nil -> nil
        not is_number(interval["low"]) or not is_number(interval["high"]) -> nil
        true -> observed_rate >= interval["low"] and observed_rate <= interval["high"]
      end

    %{
      abstained?: false,
      abstention: nil,
      observed_count: length(observed),
      brier: brier,
      covered?: covered?,
      observed_rate: observed_rate
    }
  end

  defp brier([], _completed), do: nil

  defp brier(subjects, completed) do
    total =
      Enum.sum(
        Enum.map(subjects, fn subject ->
          outcome = if MapSet.member?(completed, subject["instance_id"]), do: 1.0, else: 0.0
          :math.pow(subject["probability"] - outcome, 2)
        end)
      )

    total / length(subjects)
  end

  @doc """
  The observed success rate over a review's known subjects (`completed` over
  `completed + terminated + still_open`), or `nil` when nothing was observed.
  """
  @spec rate(AshEnterprise.Forecast.ForecastReview.t()) :: float() | nil
  def rate(review) do
    completed = length(Map.get(review.outcomes, "completed", []))
    total = observed_count(review)

    if total == 0, do: nil, else: completed / total
  end

  defp observed_count(review) do
    ["completed", "terminated", "still_open"]
    |> Enum.map(&length(Map.get(review.outcomes, &1, [])))
    |> Enum.sum()
  end

  defp summary(rows) do
    answered = Enum.reject(rows, & &1.metrics.abstained?)
    scored = Enum.filter(answered, &is_number(&1.metrics.brier))
    covered = Enum.filter(scored, &is_boolean(&1.metrics.covered?))

    %{
      cutoffs: length(rows),
      answered: length(answered),
      abstained: length(rows) - length(answered),
      abstention_rate:
        if(rows == [], do: 0.0, else: (length(rows) - length(answered)) / length(rows)),
      mean_brier: mean(Enum.map(scored, & &1.metrics.brier)),
      coverage:
        if(covered == [],
          do: nil,
          else: Enum.count(covered, & &1.metrics.covered?) / length(covered)
        )
    }
  end

  defp mean([]), do: nil

  defp mean(values) do
    Enum.sum(values) / length(values)
  end
end
