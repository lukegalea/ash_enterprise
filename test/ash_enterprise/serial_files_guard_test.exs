defmodule AshEnterprise.SerialFilesGuardTest do
  @moduledoc """
  Keeps the async suite async; the serial phase is nearly all of this suite's wall clock. The
  checks are `ScopedEnv.Guard.Case`'s (plain file reads, no database): a new serial file must be on
  `test/serial_files.txt` or say, in a comment within 4 lines above `async: false`, which global
  resource forces it; an async file writes no node-global state, itself or through a helper under
  `test/support` it calls, imports, `use`s or names in `setup`. Every list only shrinks.
  """

  use ScopedEnv.Guard.Case,
    serial_seed: "test/serial_files.txt",
    # Async files that still write global state today. Each should move to ScopedEnv.Test (or turn
    # serial with a reason) and leave this list.
    global_write_allow: [
      "test/ash_enterprise/canonical/conversation_reads_test.exs",
      "test/ash_enterprise/mdm/llm_proposer_test.exs",
      "test/mix/changed_tests_test.exs"
    ]
end
