defmodule AshEnterprise.Compliance.RepositorySettingsWorkerTest do
  @moduledoc """
  The scheduled CC8.1 sweep: the forge's own review-before-merge settings recorded as
  evidence (`method: :examine`, `environment_class: :production`), a protection that does
  not require review filed as a finding naming the producer, and a passing sweep resolving
  the findings an earlier one opened.

  The forge is served from the recorded fixtures through `Req.Test` at the transport
  boundary (`AshEnterprise.Compliance.GithubApi.Transport`); no forge is called. Runs
  `async: false`: the transport's configuration is application environment, and the
  environment is per-node.
  """

  use AshEnterprise.DataCase, async: false

  require Ash.Query

  alias AshCompliance.Ownership.Evidence
  alias AshEnterprise.Compliance.GithubApi.Transport
  alias AshEnterprise.Compliance.RepositorySettingsWorker

  @fixtures "test/fixtures/ash_enterprise/compliance/github"
  @now ~U[2026-12-03 06:00:00Z]

  setup do
    Application.put_env(:ash_enterprise, Transport,
      api: "https://api.github.test",
      token: "test-token",
      sleep: fn _ -> :ok end,
      base_backoff_ms: 0,
      req_options: [plug: {Req.Test, __MODULE__}, retry: false]
    )

    Req.Test.stub(__MODULE__, &github/1)

    on_exit(fn -> Application.delete_env(:ash_enterprise, Transport) end)

    %{org: Ash.UUID.generate()}
  end

  defp github(conn) do
    routes = %{
      "/repos/example-agency/site" => {200, "repo_site"},
      "/repos/example-agency/site/rules/branches/main" => {200, "rules_site"},
      "/repos/example-agency/site/rulesets/101" => {200, "ruleset_site"},
      "/repos/example-agency/site/branches/main/protection" => {404, "protection_404"},
      "/repos/example-agency/handbook" => {200, "repo_handbook"},
      "/repos/example-agency/handbook/rules/branches/trunk" => {200, "rules_handbook"},
      "/repos/example-agency/handbook/branches/trunk/protection" => {200, "protection_handbook"}
    }

    {status, fixture} = Map.get(routes, conn.request_path, {403, "protection_404"})

    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, File.read!("#{@fixtures}/#{fixture}.json"))
  end

  defp run(org, extra \\ []) do
    RepositorySettingsWorker.run(
      Keyword.merge(
        [
          organization: org,
          repositories: ["example-agency/site", "example-agency/handbook"],
          now: @now
        ],
        extra
      )
    )
  end

  defp artifacts(org) do
    {:ok, artifacts} = Evidence.for_control(org, "CC8.1", authorize?: false)
    Enum.filter(artifacts, &(&1.collector == RepositorySettingsWorker.producer()))
  end

  defp finding(org, scope) do
    org
    |> AshCompliance.Domain.findings_for_organization!(authorize?: false)
    |> Enum.find(
      &(&1.control_id == "CC8.1" and &1.subject_type == "repository_settings" and
          &1.subject_id == scope)
    )
  end

  test "a disabled worker does nothing" do
    Application.put_env(:ash_enterprise, RepositorySettingsWorker, enabled: false)
    on_exit(fn -> Application.delete_env(:ash_enterprise, RepositorySettingsWorker) end)

    assert {:ok, :disabled} = RepositorySettingsWorker.perform(%Oban.Job{})
  end

  test "records examine evidence per scope, findings for the checks that fail", %{org: org} do
    assert {:ok, results} = run(org)

    assert Enum.sort(Enum.map(results, &elem(&1, 0))) == [
             "github:example-agency/handbook",
             "github:example-agency/site"
           ]

    artifacts = artifacts(org)

    # One artifact per criterion and scope, examined from production.
    assert length(artifacts) == 2

    assert Enum.all?(
             artifacts,
             &(&1.control_id == "CC8.1" and &1.method == :examine and
                 &1.environment_class == :production and
                 &1.subject_type == "repository_settings")
           )

    # The handbook requires no reviews and no checks, and allows force pushes: a finding
    # naming the producer, at the scope's grain.
    assert %{status: :noncompliant, gap: "repository_settings_not_enforced"} =
             finding(org, "github:example-agency/handbook")

    assert finding(org, "github:example-agency/handbook").explanation =~
             "review_required, status_checks_required, force_push_blocked, deletion_blocked not enforced"

    # The site passes everything, so no finding and nothing to resolve.
    assert finding(org, "github:example-agency/site") == nil
  end

  test "a scope the forge refuses is unknown evidence with an error finding, and the sweep still records",
       %{org: org} do
    Req.Test.stub(__MODULE__, fn conn ->
      if conn.request_path == "/repos/example-agency/private" do
        conn |> Plug.Conn.send_resp(403, ~s({"message": "Forbidden"}))
      else
        github(conn)
      end
    end)

    assert {:ok, results} =
             run(org, repositories: ["example-agency/private", "example-agency/site"])

    assert Enum.all?(Keyword.values(results), &(&1 == :ok or is_list(&1)))

    assert %{status: :error, gap: "repository_settings_unreadable", resolved_at: nil} =
             finding(org, "github:example-agency/private")

    # The healthy repository still records.
    assert Enum.any?(artifacts(org), &(&1.subject_id == "github:example-agency/site"))
  end

  test "a passing sweep resolves the findings an earlier one opened", %{org: org} do
    assert {:ok, _} = run(org)
    assert %{resolved_at: nil} = finding(org, "github:example-agency/handbook")

    # The handbook tightens up: the next sweep resolves the finding.
    Req.Test.stub(__MODULE__, fn conn ->
      case conn.request_path do
        "/repos/example-agency/handbook/rules/branches/trunk" ->
          send_json(conn, 200, "rules_site_empty")

        "/repos/example-agency/handbook/branches/trunk/protection" ->
          send_json(conn, 200, "protection_site_admins_enforced")

        _ ->
          github(conn)
      end
    end)

    assert {:ok, _} = run(org, now: ~U[2026-12-04 06:00:00Z])

    assert %{resolved_at: %DateTime{}} = finding(org, "github:example-agency/handbook")
  end

  defp send_json(conn, status, fixture) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, File.read!("#{@fixtures}/#{fixture}.json"))
  end
end
