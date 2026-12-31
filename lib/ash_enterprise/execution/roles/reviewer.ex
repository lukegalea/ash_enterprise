defmodule AshEnterprise.Execution.Roles.Reviewer do
  @moduledoc """
  The `reviewer` role as an agent declared in code (ADR 0056): its instructions are
  `AshAgent.Roles.instructions(:reviewer)`, with their `{{variable}}` placeholders, so a run (or a
  child started with `delegate`) supplies the values in its `variables`.

  Its toolset is the workspace's reads: it reads the change and says what is wrong with it, and
  changes nothing. A child may use only what its parent has (ADR 0056).
  """

  use AshAgent.Roles.Agent,
    role: :reviewer,
    key: "execution.role.reviewer",
    model_profile: "in_zone_generative",
    tools: [
      {AshEnterprise.Execution.WorkspaceTools, :list_files},
      {AshEnterprise.Execution.WorkspaceTools, :read_file}
    ]
end
