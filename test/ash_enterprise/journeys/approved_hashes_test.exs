defmodule AshEnterprise.Journeys.ApprovedHashesTest do
  @moduledoc """
  An approved journey's declaration hash never changes. Approved runs prove that
  hash, and the guide pages, the manual and the assistant cite those runs.

  `mix ash_journeys.lock --check` compares the compiled declarations with the
  lock, but a change that alters a hash and re-approves it in the same pull
  request rewrites the lock too, and passes. So the hashes are also written out
  here, by hand, and the compiled declarations and the lock must both match
  them. A test that fails here means an approved journey's declaration changed:
  put it back. A new journey's hash is added here when it is first approved,
  and a journey that should change gets a new version instead.
  """

  use ExUnit.Case, async: true

  alias AshJourneys.Lock

  @approved %{
    # First approved in #144 (2026-11-26), en and fr.
    "revoke_a_leavers_access" =>
      "c779dc4d3696347b659685c6678a60aa30062636325456583844c87b38e0240d",
    # First approved in #193 (2026-11-30), en and fr.
    "create_and_rename_a_team" =>
      "d6a6de9ca9bf0b2ad4a914b6cb5f038ae3b12ed30e2707699db30de7e2fea137"
  }

  setup_all do
    {:ok, declared} = Lock.declared(Application.fetch_env!(:ash_journeys, :journeys))
    {:ok, lock} = Lock.read(File.cwd!())
    %{declared: declared, lock: lock}
  end

  test "every journey the lock approves has its hash written out here", %{lock: lock} do
    assert Enum.sort(Map.keys(lock.journeys)) == Enum.sort(Map.keys(@approved))
  end

  test "every approved journey compiles to the hash written out here", %{declared: declared} do
    for {id, hash} <- @approved do
      assert %{hash: ^hash} = declared[id],
             "journey #{id} now compiles to #{inspect(declared[id] && declared[id].hash)}, " <>
               "not its approved hash #{hash}; put its declaration back"
    end
  end

  test "the lock approves each journey, in every locale, at the hash written out here",
       %{lock: lock} do
    for {id, hash} <- @approved, {locale, entry} <- lock.journeys[id] do
      assert entry.hash == hash,
             "the lock approves journey #{id} in #{locale} at #{entry.hash}, not #{hash}"
    end
  end
end
