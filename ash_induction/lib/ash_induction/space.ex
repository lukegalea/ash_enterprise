defmodule AshInduction.Space do
  @moduledoc """
  The candidate space for one target IR.

  A space is pure data-in, data-out: candidates are values in the target IR,
  never quoted code. The IR's own checker (`valid?/2` and `evaluate/3`
  returning `{:error, term}`) is the sandbox — there is no `Code.eval` on this
  path and no persisted AST anywhere.

  `complexity/2` is the branch-and-bound knob: every island score in
  `AshInduction.Search` is a cost with the complexity added, so complexity is
  a lower bound on all of them. A complexity that understates true cost makes
  the pruning unsound; one that overstates it destroys recall.
  """

  @callback root(context :: term()) :: candidate :: term()

  @callback canonical_key(candidate :: term()) :: key :: term()

  @callback valid?(candidate :: term(), context :: term()) :: boolean()

  @callback evaluate(candidate :: term(), case_item :: term(), context :: term()) ::
              {:ok, prediction :: term()} | {:error, reason :: term()}

  @callback complexity(candidate :: term(), context :: term()) :: number()

  @optional_callbacks []
end
