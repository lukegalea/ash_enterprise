defmodule AshEnterprise.Telemetry.EctoSpansTest do
  use ExUnit.Case, async: true

  require OpenTelemetry.Tracer

  alias AshEnterprise.Telemetry.TestRepo

  import AshEnterprise.Telemetry.TraceHelpers

  setup do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(TestRepo, shared: false)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
  end

  defp query_spans(sql) do
    key = test_key!()
    OpenTelemetry.Tracer.with_span("the caller", do: TestRepo.query(sql))
    key |> spans() |> Enum.filter(&(&1.name =~ "repo.query"))
  end

  test "a failed query is named by its type and the database's code" do
    assert [%{status_code: :error, status_message: "Postgrex.Error code 22P02"}] =
             query_spans("SELECT 'not a number'::integer")
  end

  test "a query that runs keeps its span" do
    assert [%{status_code: :unset}] = query_spans("SELECT 1")
  end
end
