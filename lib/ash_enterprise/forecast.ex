defmodule AshEnterprise.Forecast do
  @moduledoc """
  Forecasting: issued projections over recorded workflow history (ADR 0098).

  A forecast is not a fact, not a scenario and not an action. Three records
  make that structural:

  * `ForecastSpec` — what question is being asked: the subject type, the
    horizon, the outcome partition, the minimum evidence for an answer.
  * `ForecastRun` — one *issued* projection: it pins the as-known-at cutoff
    (never the event time), the model and runner versions, the judgments it
    consumed and the split manifest, and stores either a result or a typed
    abstention. A run is immutable; issuing again is a new run.
  * `ForecastReview` — what was later observed, attached to a run after its
    window closed. A review never rebases or rewrites the run.

  `AshEnterprise.Forecast.Runner` computes a run from the recorded
  `ash_bpmn` event log; `AshEnterprise.Forecast.Backtest` replays frozen
  cutoffs and reports the metrics the plan's slices are gated on.

  Nothing here is read by a policy check or a serving path. The recent-history
  baseline is always reported beside any other model.
  """

  use Ash.Domain,
    otp_app: :ash_enterprise

  resources do
    resource AshEnterprise.Forecast.ForecastSpec do
      define :declare_forecast_spec, action: :declare
      define :list_forecast_specs, action: :read
    end

    resource AshEnterprise.Forecast.ForecastRun do
      define :issue_forecast_run, action: :issue
      define :get_forecast_run, action: :read, get_by: [:id]
      define :list_forecast_runs, action: :read
    end

    resource AshEnterprise.Forecast.ForecastReview do
      define :record_forecast_review, action: :record
      define :list_forecast_reviews, action: :read
    end
  end
end
