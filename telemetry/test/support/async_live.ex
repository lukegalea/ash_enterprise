defmodule AshEnterprise.Telemetry.TestAsyncLive do
  @moduledoc false
  # Starts a task from `handle_async`, a callback with no span, the way a page loads
  # its second round of data after the first.
  use Phoenix.LiveView

  alias AshEnterprise.Telemetry.TaskContext

  require OpenTelemetry.Tracer

  @impl true
  def mount(_params, _session, socket) do
    socket = assign(socket, :value, "loading")

    if connected?(socket) do
      {:ok, start_async(socket, :first, fn -> :ok end)}
    else
      {:ok, socket}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <p id="value">{@value}</p>
    """
  end

  @impl true
  def handle_async(:first, {:ok, :ok}, socket) do
    task =
      TaskContext.bind_with_fallback(fn ->
        OpenTelemetry.Tracer.with_span("async.second", do: :done)
      end)

    {:noreply, start_async(socket, :second, task)}
  end

  def handle_async(:second, {:ok, :done}, socket), do: {:noreply, assign(socket, :value, "done")}
end
