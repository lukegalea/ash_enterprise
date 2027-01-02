defmodule Mix.Tasks.AshEnterprise.Platform.GrantRoleTest do
  @moduledoc """
  The one task for every starter role: the role is named by key, a key that is
  not one, or an option it cannot read, is refused before the database is
  touched, and a report names the role. What `Seeder.regrant/2` writes is `data_steward_role_test.exs`.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Platform.StarterRoles
  alias Mix.Tasks.AshEnterprise.Platform.GrantRole

  test "a missing or unknown role is refused, naming every key" do
    for argv <- [[], ["--role", "no_such_role"], ["--role", "no_such_role", "--apply"]] do
      error = assert_raise Mix.Error, fn -> GrantRole.run(argv) end

      for %{key: key} <- StarterRoles.all(), do: assert(error.message =~ to_string(key))
    end
  end

  test "an option it cannot read is refused, never taken as every tenant" do
    for {argv, unread} <- [
          {["--tenant"], "--tenant"},
          {["--tennant", "acme"], "--tennant"},
          {["acme"], "acme"}
        ] do
      error =
        assert_raise Mix.Error, fn -> GrantRole.run(["--role", "on_call", "--apply"] ++ argv) end

      assert error.message =~ "cannot read"
      assert error.message =~ unread
    end
  end

  test "a report names the role, what happened to it and the grants added" do
    recipe = StarterRoles.fetch!(:on_call)

    assert GrantRole.describe(recipe, %{tenant: "t1", role: :exists, added: []}) ==
             "t1: On-call exists; no grants to add"

    assert GrantRole.describe(recipe, %{
             tenant: "t1",
             role: :would_create,
             added: [{"incident", :read, :global}]
           }) == "t1: On-call would_create; incident read (global)"
  end
end
