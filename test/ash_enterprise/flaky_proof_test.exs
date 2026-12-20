defmodule AshEnterprise.FlakyProofTest do
  # Throwaway: proves CI's flaky-test rerun. Deleted with its branch.
  use ExUnit.Case, async: true

  test "flaky proof: fails on the first run in this job, passes when rerun" do
    marker = Path.join(System.get_env("RUNNER_TEMP") || System.tmp_dir!(), "flaky-proof-ran")
    first_run? = not File.exists?(marker)
    File.write!(marker, "")
    refute first_run?, "deliberately red on the first run"
  end
end
