defmodule AshEnterprise.Showcase.UnlistedProbeTest do
  @moduledoc "A probe, removed by the next commit: a failing tier file that no list names."

  use AshEnterprise.DurabilityCase, async: false

  test "a failing durability file turns the required check red" do
    assert AshEnterprise.Durability.database() == "this probe fails on purpose"
  end
end
