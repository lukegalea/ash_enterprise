defmodule AshEnterprise.Telemetry.LiveMount do
  @moduledoc """
  A LiveView `on_mount` hook that records the mount's trace context, so a task started
  later from a callback with no span (`handle_async`, `handle_info`) still runs in the
  page's trace. See "Tasks a LiveView starts outside a span" in
  `AshEnterprise.Telemetry.TaskContext`.

      live_session :app, on_mount: [AshEnterprise.Telemetry.LiveMount] do

  It runs inside LiveView's mount span, so the recorded context is that span. Only the
  connected mount records: the dead render runs in the HTTP request's process, which
  starts no LiveView tasks. The context is kept in the LiveView's process
  (`TaskContext.mount_context/0`), not in an assign, so it never reaches the socket's
  change tracking.
  """

  alias AshEnterprise.Telemetry.TaskContext

  @doc false
  def on_mount(:default, _params, _session, %{transport_pid: pid} = socket) when is_pid(pid) do
    TaskContext.capture_mount()
    {:cont, socket}
  end

  def on_mount(:default, _params, _session, socket), do: {:cont, socket}
end
