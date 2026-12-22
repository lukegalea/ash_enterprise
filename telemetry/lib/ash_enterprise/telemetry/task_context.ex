defmodule AshEnterprise.Telemetry.TaskContext do
  @moduledoc """
  Carries the trace context, correlation id and acting user into a `Task` or any spawned
  process.

  Neither crosses a process boundary by itself, so work handed to a `Task` loses its
  place in the trace and its correlation:

      captured = TaskContext.capture()
      Task.async(fn -> TaskContext.run(captured, fn -> do_work() end) end)

  `bind/1` is the same thing for a function you hand over directly:

      Task.Supervisor.async_nolink(sup, TaskContext.bind(fn -> do_work() end))

  ## Tasks a LiveView starts outside a span

  `bind/1` captures the context of the callback that calls it. In `mount`,
  `handle_params` and `handle_event` that is the callback's span. `handle_async` and
  `handle_info` have none: LiveView emits no telemetry for them, and
  `AshEnterprise.Telemetry.BrowserContext` detaches each span's context when the
  callback ends. A task bound there runs under an empty context and becomes a trace
  of its own.

  `bind_with_fallback/1` falls back to the context of the LiveView's connected mount
  when the calling callback has no span open. Add `AshEnterprise.Telemetry.LiveMount`
  to the `live_session`, which records that context with `capture_mount/0`:

      live_session :app, on_mount: [MyAppWeb.ActorHook, AshEnterprise.Telemetry.LiveMount] do

      def handle_async(:load, {:ok, rows}, socket) do
        {:noreply, start_async(socket, :stats, TaskContext.bind_with_fallback(fn -> stats(rows) end))}
      end

  | Called from | `bind/1` | `bind_with_fallback/1` |
  |---|---|---|
  | `mount`, `handle_params`, `handle_event` | the callback's span | the callback's span |
  | `handle_async`, `handle_info` | empty: a new root trace | the mount's span and correlation |
  | a process with no mount recorded | the current context | the current context |

  `bind_with_fallback/1` takes one argument, so it can also stand in for `bind/1` as a
  task wrapper hook (`config :ash_a2ui, task_wrapper: {TaskContext, :bind_with_fallback}`).

  ### Call it in the LiveView process

  The mount context lives in the LiveView's process. Call `bind_with_fallback/1` there,
  as the function you pass to `start_async` or `Task`, or through a task wrapper hook the
  library calls before it spawns. Called inside the task, `mount_context/0` is nil and
  it is `bind/1` of the task's own, empty, context: the task is a root trace and
  nothing says so.

  It covers only the tasks something wraps. A host-written Ash tracer that adopted the
  mount's context from inside any task (through `$callers`) covered every task the
  LiveView started, wrapped or not. Before removing one, wrap each `start_async` and
  `Task` the LiveView starts outside a span, or set the library's task wrapper hook.

  ### Which trace the work lands in

    * Work that continues an event but starts from `handle_async` or `handle_info`
      (the second step of a load the event began) is filed under the mount's trace
      and correlation, not the event's. That is where it went before this function
      too, through the correlation id `BrowserContext` keeps from the mount. To keep it
      under the event, capture in `handle_event` and pass the capture on, to
      `bind_with_fallback/2` or `run/2`.
    * On a long-lived page, every timer tick and PubSub refresh bound this way joins
      the one mount trace, and a global task wrapper binds all of them. A trace that
      grows for hours can pass the span limits of the collector or backend, which
      then drop or truncate it. Bind a periodic refresh with `bind/1`, or under a span
      of its own, so each one is a trace.
    * The actor is the current process's. Only a process with no actor falls back to
      the mount's. After `AshEnterprise.Telemetry.Actor.clear/0` with no remount, a
      later task's spans carry the mount's `enduser.*` attributes again. That is a
      telemetry attribute only: the Ash actor a task runs with is whatever the host
      passes it.
  """

  alias AshEnterprise.Telemetry.Actor
  alias AshEnterprise.Telemetry.Settings
  alias OpenTelemetry.Ctx
  alias OpenTelemetry.Tracer

  @enforce_keys [:ctx, :correlation]
  defstruct [:ctx, :correlation, actor: %{}]

  @type t :: %__MODULE__{ctx: term(), correlation: String.t() | nil, actor: map()}

  @mount_key {__MODULE__, :mount}

  @doc "Captures the current trace context and correlation id."
  @spec capture() :: t()
  def capture do
    %__MODULE__{
      ctx: Ctx.get_current(),
      correlation: Settings.correlation().current(),
      actor: Actor.current()
    }
  end

  @doc """
  Captures the current context and records it as this process's mount context, the
  fallback `bind_with_fallback/1` uses. `AshEnterprise.Telemetry.LiveMount` calls it
  during a LiveView's connected mount, while the mount span is current.
  """
  @spec capture_mount() :: t()
  def capture_mount do
    captured = capture()
    Process.put(@mount_key, captured)
    captured
  end

  @doc "The context `capture_mount/0` recorded in this process, or nil."
  @spec mount_context() :: t() | nil
  def mount_context, do: Process.get(@mount_key)

  @doc "Runs `fun` under `captured`, then restores the previous context."
  @spec run(t(), (-> result)) :: result when result: var
  def run(%__MODULE__{} = captured, fun) when is_function(fun, 0) do
    token = Ctx.attach(captured.ctx)
    previous_actor = Actor.current()
    if map_size(captured.actor) > 0, do: Actor.restore(captured.actor)

    try do
      with_correlation(captured.correlation, fun)
    after
      Ctx.detach(token)
      Actor.restore(previous_actor)
    end
  end

  @doc "Wraps `fun` so it runs under the context captured now."
  @spec bind((-> result)) :: (-> result) when result: var
  def bind(fun) when is_function(fun, 0) do
    captured = capture()
    fn -> run(captured, fun) end
  end

  @doc """
  Wraps `fun` like `bind/1`, falling back to the mount context this process recorded
  (`capture_mount/0`) when no span is open now. See the moduledoc for when to use it.
  """
  @spec bind_with_fallback((-> result)) :: (-> result) when result: var
  def bind_with_fallback(fun), do: bind_with_fallback(fun, mount_context())

  @doc """
  Wraps `fun` like `bind/1`, falling back to `fallback` when no span is open now.

  With the fallback, the task runs under its trace context and its correlation id (the
  current one only when the fallback has none), so the two always come from the same
  place. The actor is the current one, or the fallback's when the current process has
  none. A nil fallback makes this `bind/1`.

  Call it in the process that holds the context you want; see "Call it in the LiveView
  process" in the moduledoc.
  """
  @spec bind_with_fallback((-> result), t() | nil) :: (-> result) when result: var
  def bind_with_fallback(fun, fallback) when is_function(fun, 0) do
    captured = fill_from(capture(), fallback)
    fn -> run(captured, fun) end
  end

  defp fill_from(%__MODULE__{} = captured, %__MODULE__{} = fallback) do
    if Tracer.current_span_ctx(captured.ctx) == :undefined do
      %__MODULE__{
        ctx: fallback.ctx,
        correlation: fallback.correlation || captured.correlation,
        actor: if(map_size(captured.actor) > 0, do: captured.actor, else: fallback.actor)
      }
    else
      captured
    end
  end

  defp fill_from(captured, nil), do: captured

  defp with_correlation(nil, fun), do: fun.()
  defp with_correlation(id, fun), do: Settings.correlation().with_correlation(id, fun)
end
