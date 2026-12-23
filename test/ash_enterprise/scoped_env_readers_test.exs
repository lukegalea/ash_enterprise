defmodule AshEnterprise.ScopedEnvReadersTest do
  @moduledoc """
  The application readers a test varies read through `ScopedEnv`: a test's
  `ScopedEnv.Test` override is seen by its own process tree and by no other
  process, which keeps reading the global value. So the tests that vary them
  can run async.
  """

  use AshEnterprise.DataCase, async: true

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]
  import AshEnterprise.Test.LineageFixtures, only: [event: 4]

  alias AshEnterprise.Journeys.OperatedTenant
  alias AshEnterprise.Lineage.{Run, Store, Transport}
  alias ScopedEnv.Test, as: Env

  # Runs `fun` in a process outside this test's tree (no `$callers`, no `$ancestors`), with
  # this test's sandbox connection, and returns what it returned.
  defp outside(fun) do
    test = self()
    ref = make_ref()

    pid =
      spawn(fn ->
        receive do
          :go -> send(test, {ref, fun.()})
        end
      end)

    Ecto.Adapters.SQL.Sandbox.allow(AshEnterprise.Repo, test, pid)
    send(pid, :go)
    assert_receive {^ref, value}, 5_000
    value
  end

  defp event(run_id), do: event(:complete, "scoped", "env.reader", run_id: run_id)

  test "Lineage.Transport posts through this test's backend; another process posts nothing" do
    test = self()
    Env.put_env(:ash_open_lineage, :http_base_url, "https://marquez.example.test")

    Env.put_env(:ash_enterprise, Transport,
      poster: fn event ->
        send(test, {:posted, event})
        :ok
      end
    )

    run_id = Ash.UUID.generate()
    assert :ok = Transport.send(event(run_id), %{})
    assert_receive {:posted, %{"run" => %{"runId" => ^run_id}}}, 1_000

    other = Ash.UUID.generate()
    assert :ok = outside(fn -> Transport.send(event(other), %{}) end)
    refute_receive {:posted, %{"run" => %{"runId" => ^other}}}, 200
  end

  test "Lineage.Store records inline for this test; another process keeps the store off" do
    admin = tenant!()
    Env.merge_env(:ash_enterprise, Store, mode: :inline)

    mine = Ash.UUID.generate()
    assert :ok = Store.record(event(mine), %{tenant: admin.tenant})
    assert %Run{} = Ash.get!(Run, mine, authorize?: false, tenant: admin.tenant)

    other = Ash.UUID.generate()
    assert :ok = outside(fn -> Store.record(event(other), %{tenant: admin.tenant}) end)
    assert {:error, _not_found} = Ash.get(Run, other, authorize?: false, tenant: admin.tenant)
  end

  test "Journeys.OperatedTenant reads this test's journeys; another process the configured ones" do
    configured = outside(&OperatedTenant.journeys/0)
    assert map_size(configured) > 0

    Env.put_env(:ash_journeys, :journeys, [])
    assert OperatedTenant.journeys() == %{}
    assert outside(&OperatedTenant.journeys/0) == configured
  end

  test "Application sets the ACP agent info unless this test's config names one" do
    Env.delete_env(:ash_acp, :agent_info)
    Env.put_env(:ash_enterprise, :product_name, "Scoped Ops")
    assert %{name: "scoped-ops", title: "Scoped Ops"} = AshEnterprise.Application.acp_agent_info()

    Env.put_env(:ash_acp, :agent_info, %{name: "explicit"})
    assert AshEnterprise.Application.acp_agent_info() == nil

    # Booted, the application set it globally, so a process outside this test sets nothing.
    assert outside(&AshEnterprise.Application.acp_agent_info/0) == nil
  end
end
