defmodule AshEnterprise.Telemetry.TaskContextTest do
  use ExUnit.Case, async: true

  alias AshEnterprise.Telemetry.Actor
  alias AshEnterprise.Telemetry.Correlation
  alias AshEnterprise.Telemetry.TaskContext
  alias OpenTelemetry.Tracer

  import AshEnterprise.Telemetry.TraceHelpers

  require OpenTelemetry.Tracer

  test "a task runs under the captured span and correlation" do
    key = test_key!()
    id = Correlation.start_new()

    Tracer.with_span "parent.span" do
      captured = TaskContext.capture()

      task =
        Task.async(fn ->
          TaskContext.run(captured, fn ->
            AshEnterprise.Telemetry.TestKey.put(key)
            Tracer.with_span("child.in.task", do: Correlation.current())
          end)
        end)

      assert Task.await(task) == id
    end

    assert span_named(key, "child.in.task").parent_span_id ==
             span_named(key, "parent.span").span_id
  end

  test "without capture, a task has neither" do
    Correlation.start_new()

    Tracer.with_span "lonely" do
      assert Task.await(Task.async(fn -> {Correlation.current(), Tracer.current_span_ctx()} end)) ==
               {nil, :undefined}
    end
  end

  test "bind captures at call time" do
    id = Correlation.start_new()
    bound = TaskContext.bind(&Correlation.current/0)
    Correlation.put("later")

    assert Task.await(Task.async(bound)) == id
  end

  test "run restores the context afterwards" do
    Correlation.put("outer")

    captured = %TaskContext{ctx: OpenTelemetry.Ctx.new(), correlation: "inner"}

    assert TaskContext.run(captured, &Correlation.current/0) == "inner"
    assert Correlation.current() == "outer"
  end

  test "run restores the context after a raise" do
    Correlation.put("outer")
    captured = %TaskContext{ctx: OpenTelemetry.Ctx.new(), correlation: "inner"}

    assert_raise RuntimeError, fn -> TaskContext.run(captured, fn -> raise "boom" end) end

    assert Correlation.current() == "outer"
  end

  test "a nil correlation leaves the current one in place" do
    Correlation.put("kept")
    captured = %TaskContext{ctx: OpenTelemetry.Ctx.new(), correlation: nil}

    assert TaskContext.run(captured, &Correlation.current/0) == "kept"
  end

  describe "bind_with_fallback" do
    defp run_task(bound), do: Task.await(Task.async(bound))

    defp traced_task(key) do
      fn ->
        AshEnterprise.Telemetry.TestKey.put(key)
        Tracer.with_span("task.span", do: Correlation.current())
      end
    end

    test "with a span open, the task runs under it, not the mount's" do
      key = test_key!()
      Tracer.with_span("mount.span", do: TaskContext.capture_mount())

      Tracer.with_span "event.span" do
        run_task(TaskContext.bind_with_fallback(traced_task(key)))
      end

      assert span_named(key, "task.span").parent_span_id ==
               span_named(key, "event.span").span_id
    end

    test "with no span open, the task runs under the mount's span and correlation" do
      key = test_key!()
      id = Correlation.start_new()
      Tracer.with_span("mount.span", do: TaskContext.capture_mount())
      Correlation.clear()

      assert Tracer.current_span_ctx() == :undefined
      assert run_task(TaskContext.bind_with_fallback(traced_task(key))) == id

      task_span = span_named(key, "task.span")
      mount_span = span_named(key, "mount.span")
      assert task_span.trace_id == mount_span.trace_id
      assert task_span.parent_span_id == mount_span.span_id
    end

    test "the mount's correlation goes with the mount's trace" do
      id = Correlation.start_new()
      Tracer.with_span("mount.span", do: TaskContext.capture_mount())
      Correlation.start_new()

      assert run_task(TaskContext.bind_with_fallback(&Correlation.current/0)) == id
    end

    test "the actor is the current one, not the mount's" do
      Actor.put(id: "mount-user")
      Tracer.with_span("mount.span", do: TaskContext.capture_mount())
      Actor.put(id: "later-user")

      assert run_task(TaskContext.bind_with_fallback(&Actor.current/0)) ==
               %{"enduser.id": "later-user"}
    end

    test "an event's capture as the fallback gives a later task the event's trace and correlation" do
      key = test_key!()
      id = Correlation.start_new()
      event = Tracer.with_span("event.span", do: TaskContext.capture())
      Correlation.put("later")

      assert run_task(TaskContext.bind_with_fallback(traced_task(key), event)) == id

      assert span_named(key, "task.span").parent_span_id ==
               span_named(key, "event.span").span_id
    end

    test "with no span and no mount recorded, the task has an empty context" do
      key = test_key!()
      assert TaskContext.mount_context() == nil

      run_task(TaskContext.bind_with_fallback(traced_task(key)))

      assert span_named(key, "task.span").parent_span_id == :undefined
    end

    test "an explicit nil fallback is bind/1" do
      key = test_key!()
      Tracer.with_span("mount.span", do: TaskContext.capture_mount())

      run_task(TaskContext.bind_with_fallback(traced_task(key), nil))

      assert span_named(key, "task.span").parent_span_id == :undefined
    end
  end
end
