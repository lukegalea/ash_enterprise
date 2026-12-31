defmodule AshEnterprise.Execution.Roles.Verifier do
  @moduledoc """
  The `verifier` role as an agent declared in code (ADR 0056): its instructions are
  `AshAgent.Roles.instructions(:verifier)`, with their `{{variable}}` placeholders, so a run (or a
  child started with `delegate`) supplies the values in its `variables`.

  Its toolset is the workspace's reads. The coding harness also gives its verifier a test
  command and compile diagnostics tools; the host has no workspace test or diagnostics tool, so
  they are not in this toolset. A child may use only what its parent has (ADR 0056).
  """

  use AshAgent.Roles.Agent,
    role: :verifier,
    key: "execution.role.verifier",
    model_profile: "in_zone_generative",
    tools: [
      {AshEnterprise.Execution.WorkspaceTools, :list_files},
      {AshEnterprise.Execution.WorkspaceTools, :read_file}
    ]
end
