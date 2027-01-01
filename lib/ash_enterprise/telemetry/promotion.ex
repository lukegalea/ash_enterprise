defmodule AshEnterprise.Telemetry.Promotion do
  @moduledoc """
  The promotion loop's spans (`[:ash_promotion, ...]`, ADR 0102), attached at boot
  (`attach/0`, from `AshEnterprise.Application`).

    * **An ask** (`[:ash_promotion, :ask]`) is a `promotion.ask {slot key}` internal
      span under whatever trace the caller is in. It carries the slot key, the epoch,
      the kind, the candidate and the request id, and ends `ok` only for an answer
      (`promotion.outcome` `answered`); its duration is the ask's, in microseconds.
    * **A slot act** (`[:ash_promotion, :slot, :build_shadow | :promote | :rollback |
      :purge]`) is an instantaneous `promotion.{act} {slot key}` span — the act is a
      recorded fact, so its span is one. A purge the machinery refused ends error
      with `promotion.in_flight` the reference count it stopped at.
    * **A shadow divergence** (`[:ash_promotion, :shadow, :diff]`) is an event on the
      ask span it belongs to — the shadow lane runs inside the ask's span — or an
      instantaneous span of its own when a replay fired outside an ask.
    * **A computed reading** (`[:ash_promotion, :reading, :computed]`) is an event on
      the sweep's current span, or an instantaneous span of its own.

  ## Content stays out

  As everywhere in this tracer: no span carries a request payload, an answer value or
  the contents of a residual ref. The seam's case ids ride the spans and the seam rows
  only — never a metric label — and `promotion.residual` says only that an unknown
  took a route, not which value went.
  """

  require OpenTelemetry.Tracer

  @handler "ash_enterprise-promotion"

  @doc "Attaches the promotion span handlers. Called once, at boot."
  @spec attach() :: :ok
  def attach do
    events = [
      [:ash_promotion, :ask, :start],
      [:ash_promotion, :ask, :stop],
      [:ash_promotion, :ask, :exception],
      [:ash_promotion, :shadow, :diff],
      [:ash_promotion, :slot, :build_shadow],
      [:ash_promotion, :slot, :promote],
      [:ash_promotion, :slot, :rollback],
      [:ash_promotion, :slot, :purge],
      [:ash_promotion, :slot, :purge, :refused],
      [:ash_promotion, :reading, :computed]
    ]

    case :telemetry.attach_many(@handler, events, &__MODULE__.on_event/4, nil) do
      :ok -> :ok
      {:error, :already_exists} -> :ok
    end
  end

  @doc false
  defp span_key(meta),
    do: Map.get(meta, :telemetry_span_context) || Map.get(meta, :request_id)

  def on_event(event, measurements, meta, _config)

  def on_event([:ash_promotion, :ask, :start], _m, meta, _) do
    span_ctx =
      OpenTelemetry.Tracer.start_span("promotion.ask " <> to_string(meta.slot_key), %{
        kind: :internal,
        attributes: ask_attributes(meta)
      })

    token = OpenTelemetry.Tracer.set_current_span(span_ctx)
    Process.put({__MODULE__, span_key(meta)}, {span_ctx, token})
    :ok
  end

  def on_event([:ash_promotion, :ask, :stop], %{duration: duration}, meta, _) do
    case Process.delete({__MODULE__, span_key(meta)}) do
      {span_ctx, token} ->
        OpenTelemetry.Span.set_attributes(span_ctx, %{
          "promotion.outcome" => to_string(meta.outcome),
          "promotion.residual" => meta.residual == true,
          "promotion.duration_us" => duration
        })

        if meta.outcome == :answered do
          OpenTelemetry.Span.set_status(span_ctx, OpenTelemetry.status(:ok))
        else
          # An unknown is the honest answer the residual took; a refusal and an
          # error are the ask failing its caller.
          OpenTelemetry.Span.set_status(
            span_ctx,
            OpenTelemetry.status(:error, to_string(meta.outcome))
          )
        end

        OpenTelemetry.Span.end_span(span_ctx)
        OpenTelemetry.Ctx.detach(token)

      nil ->
        :ok
    end
  end

  def on_event([:ash_promotion, :ask, :exception], _m, meta, _) do
    case Process.delete({__MODULE__, span_key(meta)}) do
      {span_ctx, token} ->
        OpenTelemetry.Span.set_status(span_ctx, OpenTelemetry.status(:error, error_type(meta)))
        OpenTelemetry.Span.end_span(span_ctx)
        OpenTelemetry.Ctx.detach(token)

      nil ->
        :ok
    end
  end

  def on_event([:ash_promotion, :slot, act], _m, meta, _)
      when act in [:build_shadow, :promote, :rollback, :purge] do
    one_shot(
      "promotion." <> to_string(act) <> " " <> to_string(meta.slot_key),
      act_attributes(meta)
    )
  end

  def on_event([:ash_promotion, :slot, :purge, :refused], _m, meta, _) do
    one_shot("promotion.purge refused " <> to_string(meta.slot_key), %{
      "promotion.slot_key" => to_string(meta.slot_key),
      "promotion.in_flight" => meta.references
    })
  end

  def on_event([:ash_promotion, :shadow, :diff], _m, meta, _) do
    event(
      "promotion.shadow_diff",
      %{
        "promotion.slot_key" => to_string(meta.slot_key),
        "promotion.candidate_id" => to_string(meta.candidate_id || ""),
        "promotion.request_id" => to_string(meta.request_id || ""),
        "promotion.value_changed" => meta.value_changed == true
      }
    )
  end

  def on_event([:ash_promotion, :reading, :computed], _m, meta, _) do
    event(
      "promotion.reading_computed",
      %{
        "promotion.slot_key" => to_string(meta.slot_key),
        "promotion.asks" => (meta.reading && meta.reading[:asks]) || 0
      }
    )
  end

  def on_event(_other, _m, _meta, _), do: :ok

  # An instantaneous span: the fact is already settled, so the span starts and
  # ends here, under whatever trace was current.
  defp one_shot(name, attributes) do
    span_ctx = OpenTelemetry.Tracer.start_span(name, %{kind: :internal, attributes: attributes})
    OpenTelemetry.Span.end_span(span_ctx)
    :ok
  end

  # An event on the ask span it belongs to, or an instantaneous span of its own.
  defp event(name, attributes) do
    case :otel_tracer.current_span_ctx() do
      :undefined -> one_shot(name, attributes)
      span_ctx -> OpenTelemetry.Span.add_event(span_ctx, name, attributes)
    end
  end

  defp ask_attributes(meta) do
    %{
      "promotion.slot_key" => to_string(meta.slot_key),
      "promotion.epoch" => meta.epoch,
      "promotion.kind" => to_string(meta.kind),
      "promotion.candidate_id" => to_string(meta.candidate_id || ""),
      "promotion.request_id" => to_string(meta.request_id || "")
    }
    |> Map.reject(fn {_k, v} -> v == "" end)
  end

  defp act_attributes(meta) do
    ask_attributes(meta)
    |> Map.put("promotion.actor_type", meta[:actor_type] && to_string(meta.actor_type))
  end

  defp error_type(meta) do
    case meta[:reason] do
      %struct{} -> to_string(struct)
      other -> to_string(other)
    end
  end
end
