defmodule AshEnterprise.Telemetry.EctoSpans do
  @moduledoc """
  `OpentelemetryEcto`, with a failed query's error named.

  The span's status says what `AshEnterprise.Telemetry.Failure` may: the error's type, and the
  code and constraint the database gave. Everything else is `OpentelemetryEcto`'s.
  """

  alias AshEnterprise.Telemetry.Failure

  @doc "As `OpentelemetryEcto.setup/2`, in its place."
  @spec setup([atom()], keyword()) :: :ok | {:error, :already_exists}
  def setup(prefix, config \\ []) do
    event = prefix ++ [:query]
    :telemetry.attach({__MODULE__, event}, event, &__MODULE__.handle_event/4, config)
  end

  @doc false
  def handle_event(event, measurements, %{result: {:error, error}} = metadata, config)
      when is_exception(error) do
    named = RuntimeError.exception(error |> Failure.new() |> Failure.describe())
    metadata = %{metadata | result: {:error, named}}
    OpentelemetryEcto.handle_event(event, measurements, metadata, config)
  end

  def handle_event(event, measurements, metadata, config),
    do: OpentelemetryEcto.handle_event(event, measurements, metadata, config)
end
