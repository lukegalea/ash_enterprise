defmodule Mix.Tasks.AshEnterprise.Platform.GrantRoleTest do
  @moduledoc """
  The one task for every starter role: the role is named by key, a key that is
  not one, or an option it cannot read, is refused before the database is
  touched, and a report names the role. What `Seeder.regrant/2` writes is `data_steward_role_test.exs`.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Mix.Helpers
  alias AshEnterprise.Platform.StarterRoles
  alias Mix.Tasks.AshEnterprise.Platform.{GrantOperator, GrantRole}

  test "a missing or unknown role is refused, naming every key" do
    for argv <- [[], ["--role", "no_such_role"], ["--role", "no_such_role", "--apply"]] do
      error = assert_raise Mix.Error, fn -> GrantRole.run(argv) end

      for %{key: key} <- StarterRoles.all(), do: assert(error.message =~ to_string(key))
    end
  end

  test "options that do not parse are refused before the database is touched" do
    for wrong <- [["--tenant"], ["--tenat", "acme"], ["acme"], ["--apply=perhaps"]] do
      assert_raise Mix.Error, ~r/cannot read/, fn ->
        GrantRole.run(["--role", "on_call" | wrong])
      end

      assert_raise Mix.Error, ~r/cannot read/, fn ->
        GrantOperator.run(["--email", "someone@example.test" | wrong])
      end
    end
  end

  test "an option given twice is refused, and nothing is done" do
    assert_raise Mix.Error, ~r/nothing was done: cannot read --tenant given twice/, fn ->
      GrantRole.run(~w(--role on_call --tenant a --tenant b))
    end

    assert_raise Mix.Error, ~r/nothing was done: cannot read --email given twice/, fn ->
      GrantOperator.run(~w(--email a@example.test --email b@example.test))
    end

    assert Helpers.parse_opts!(~w(--only a --only b), only: [:string, :keep]) ==
             [only: "a", only: "b"]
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
