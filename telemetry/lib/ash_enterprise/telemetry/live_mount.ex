defmodule AshEnterprise.Telemetry.LiveMount do
  @moduledoc """
  A LiveView `on_mount` hook that records the mount's trace context, so a task started
  later from a callback with no span (`handle_async`, `handle_info`) still runs in the
  page's trace. See "Tasks a LiveView starts outside a span" in
  `AshEnterprise.Telemetry.TaskContext`.

      live_session :app, on_mount: [MyAppWeb.ActorHook, AshEnterprise.Telemetry.LiveMount] do

  Put it after the hook that calls `AshEnterprise.Telemetry.Actor.put/1`, so the
  recorded context carries the actor.

  A LiveView rendered with `live_render` does not run its parent's `live_session` hooks.
  To cover its tasks, opt it in at module level:

      on_mount AshEnterprise.Telemetry.LiveMount

  It runs inside LiveView's mount span, so the recorded context is that span. Only the
  connected mount records: the dead render runs in the HTTP request's process, which
  starts no LiveView tasks. The context is kept in the LiveView's process
  (`TaskContext.mount_context/0`), not in an assign, so it never reaches the socket's
  change tracking.

  Nothing it does can fail the mount: an error while capturing (a raising correlation
  module, say) leaves no mount context recorded, and tasks then bind as with
  `TaskContext.bind/1`.
  """

  alias AshEnterprise.Telemetry.TaskContext

  @doc false
  def on_mount(:default, _params, _session, %{transport_pid: pid} = socket) when is_pid(pid) do
    capture()
    {:cont, socket}
  end

  def on_mount(:default, _params, _session, socket), do: {:cont, socket}

  defp capture do
    TaskContext.capture_mount()
  catch
    _kind, _reason -> :ok
  end
end
