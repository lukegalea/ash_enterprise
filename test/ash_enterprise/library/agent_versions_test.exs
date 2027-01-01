defmodule AshEnterprise.Library.AgentVersionsTest do
  @moduledoc """
  Agent versions in the Library (ADR 0100): each tool and the model profile a version uses is
  pinned by its fingerprint, and what has no fingerprint, or another one now, refuses the act.
  SYNTHETIC data only.
  """

  # The model a deployment serves is a global setting, and these tests change it.
  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.LibraryFixtures, only: [as: 1]
  import Ecto.Query, only: [from: 2]

  alias AshEnterprise.Execution.AgentVersion
  alias AshEnterprise.Library
  alias AshEnterprise.Library.{Nomination, Offer, Versions}
  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterprise.Test.Execution.{NoteTaker, Runs}
  alias AshPlatform.Library.Ref

  @grants [{AgentVersion, :read, :global}] ++
            for(
              resource <- [Nomination, Offer],
              verb <- [:read, :create, :write],
              do: {resource, verb, :global}
            )

  setup do
    Runs.in_zone!()
    clinic = Runs.clinic!()

    %{
      clinic: clinic,
      cat: DailyFixtures.member!(clinic.admin, "Library Cat", @grants),
      dan: DailyFixtures.member!(clinic.admin, "Library Dan", @grants),
      version: Runs.publish!(clinic.admin, clinic.approver, NoteTaker)
    }
  end

  test "is nominated, reviewed and offered with each tool and its model profile pinned", ctx do
    assert {:ok, nomination} = nominate(ctx.cat, ctx.version)

    assert [profile | tools] = Enum.sort_by(nomination.dependencies, &{&1["type"], &1["key"]})
    assert %{"type" => "model_profile", "key" => "in_zone_generative"} = profile
    assert profile["version"] == profile["content_hash"]
    assert profile["content_hash"] =~ ~r/\A[0-9a-f]{64}\z/

    # Every tool of the version, by the digest it was written with.
    written = for tool <- ctx.version.toolset, do: {tool["target"], tool["target_digest"]}
    assert written != []
    assert Enum.sort(written) == for(tool <- tools, do: {tool["key"], tool["content_hash"]})
    assert Enum.all?(tools, &(&1["type"] == "tool" and &1["version"] == &1["content_hash"]))

    assert {:ok, accepted} = review(ctx.dan, nomination)
    assert {:ok, offer} = Library.offer(accepted.id, as(ctx.cat))

    uses = Ash.load!(offer, :uses, as(ctx.dan)).uses
    assert uses =~ "in_zone_generative, fingerprint #{String.slice(profile["version"], 0, 12)}"
    refute uses =~ profile["version"]
  end

  test "is listed to be put forward, with when it was published", ctx do
    rows = Library.list_candidates!(as(ctx.cat))
    row = Enum.find(rows, &(&1.id == "agent/#{ctx.version.id}"))

    assert row.published_at == ctx.version.published_at
  end

  test "is refused when a tool is no longer what the version was written with", ctx do
    toolset = Enum.map(ctx.version.toolset, &%{&1 | "target_digest" => String.duplicate("0", 64)})
    rewrite_agent!(ctx.version, toolset: toolset)

    assert refusal(nominate(ctx.cat, ctx.version)) =~
             "is not the content that was named"
  end

  test "is refused when a tool has no digest, or is not there", ctx do
    [tool | _] = ctx.version.toolset
    rewrite_agent!(ctx.version, toolset: [%{tool | "target_digest" => nil}])

    assert refusal(nominate(ctx.cat, ctx.version)) =~
             "has a dependency with no version, content hash"

    rewrite_agent!(ctx.version, toolset: [%{tool | "target" => "no_such_tool"}])
    assert refusal(nominate(ctx.cat, ctx.version)) =~ "was not found"
  end

  test "is refused where its model profile is not what the deployment serves", ctx do
    rewrite_agent!(ctx.version, model_profile: "another_profile")

    assert refusal(nominate(ctx.cat, ctx.version)) =~
             "has a dependency with no version, content hash"
  end

  test "is refused when its answer is a type of this application's own", ctx do
    rewrite_agent!(ctx.version, output_type: "AshEnterprise.Some.Type")

    assert refusal(nominate(ctx.cat, ctx.version)) =~
             "has a dependency with no version, content hash"
  end

  test "is not offered once the deployment serves another model under the profile", ctx do
    {:ok, nomination} = nominate(ctx.cat, ctx.version)
    {:ok, accepted} = review(ctx.dan, nomination)

    # `Runs.in_zone!/0` puts the setting back when the test ends.
    ai = Application.get_env(:ash_enterprise, :ai)
    ai = put_in(ai, [:in_zone_generative, :model], "synthetic/another-model")
    Application.put_env(:ash_enterprise, :ai, ai)

    assert {:error, _changed} = Library.offer(accepted.id, as(ctx.cat))
    assert Ash.read!(Offer, authorize?: false) == []
  end

  test "names nothing when a tool's version and fingerprint differ", ctx do
    [%{"target" => key, "target_digest" => digest} | _] = ctx.version.toolset

    resolve = fn version ->
      {:ok, ref} =
        Ref.new(%{type: "tool", key: key, version: version, content_hash: digest})

      Versions.resolve(ref, as(ctx.cat))
    end

    assert {:ok, %{content_hash: ^digest, dependencies: []}} = resolve.(digest)
    assert {:error, :not_found} = resolve.("1")
  end

  defp nominate(person, version) do
    Library.nominate(
      %{
        type: "agent",
        key: version.key,
        version: to_string(version.version),
        content_hash: version.content_hash,
        purpose: "SYNTHETIC: taking notes",
        positive_case: "SYNTHETIC: test/notes_test.exs",
        negative_case: "SYNTHETIC: never for diagnoses"
      },
      as(person)
    )
  end

  defp review(person, nomination),
    do:
      Library.review_nomination(
        nomination,
        :accepted,
        %{review_note: "SYNTHETIC: checked"},
        as(person)
      )

  # The stored content changes under the same version, as only a repair past the actions could.
  defp rewrite_agent!(version, changes) do
    {1, _} =
      AshEnterprise.Repo.update_all(
        from(v in AgentVersion, where: v.id == ^version.id),
        set: changes
      )
  end

  defp refusal({:error, error}),
    do: error |> Ash.Error.to_error_class() |> Exception.message()
end
