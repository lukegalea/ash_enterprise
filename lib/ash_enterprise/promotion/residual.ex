defmodule AshEnterprise.Promotion.Residual do
  @moduledoc """
  The route a slot's `:unknown` takes (`AshPromotion.Residual`, invariant I9 — an
  adapter's `:unknown` is never coerced; `config :ash_promotion, residual:` binds this
  module).

  ## The kinds, as this host can answer them today

    * **`question`** — the target names a declared judged question,
      `"Resource#question_name"`, and the route asks its generated judge action
      (`judge_<name>`) with the packet's payload as the `%{"input" => ...}` map, as the
      `oban` system actor — the same act `AshEnterprise.Mdm.SecondOpinion` runs. A
      real answer is `{:answered, answer, ref}`; an instrument that fails is
      `{:error, reason}` and the ask refuses, never guesses.
    * **`human_verdict`** — this host's verdict requests are bandings
      (`AshEnterprise.SystemOne.Banding.awaiting_verdict`), built from judgments; an
      ask at a slot has no judgment to band yet, so the route answers
      `{:unknown, ref}` with the ref naming the seam row — the unknown stays on the
      slot's reading (`unknown_share`) and in the seam journal, which is where the
      reviewer looks. The route never answers, and never guesses.
    * **`attention`** — the ask stays unknown (I9) and the route raises an
      `AshEnterprise.Promotion.AttentionEntry`, which `AshEnterprise.Attention` reads
      as a `:promotion` item. The entry names the slot key, the request id and the
      route's target (for `agent.gate`: `"gate review"`), so a person can look at the
      call the slot could not settle.
    * **`none`**, an unknown kind or an unknown target — `{:unknown, ref}`.

  `ref` is what the seam journal records on the row's `result.residual`, so a reader
  can always see which route an unknown took and why it did not answer.
  """

  @behaviour AshPromotion.Residual

  alias AshEnterprise.Platform.SystemActor

  @impl true
  def route(route, packet, _ctx) do
    ref = ref(route, packet)

    case route_kind(route) do
      {:ok, resource, question, action} ->
        ask_judge(resource, question, action, packet, ref)

      {:attention, target} ->
        raise_attention(packet, target, ref)

      _unroutable ->
        {:unknown, ref}
    end
  end

  # Attention is a read model (ADR 0092): the unknown's entry is a record with a
  # state, raised here and left for the person. The ask stays unknown.
  defp raise_attention(packet, target, ref) do
    _ =
      AshEnterprise.Promotion.AgentGate.raise_residual(
        packet.slot_key,
        packet.request_id,
        target
      )

    {:unknown, ref}
  end

  # `"Resource#question_name"`: the resource declares the question, its generated
  # `judge_<name>` action answers it. The action is found by name string — a target
  # from data never mints an atom (iron law 10).
  defp route_kind(%{"kind" => kind, "target" => target})
       when kind in ["question", :question] and is_binary(target) do
    case String.split(target, "#", parts: 2) do
      [resource_string, question] when question != "" ->
        resource = string_to_existing(resource_string)
        prefix = "judge_" <> question

        action =
          resource &&
            resource
            |> Ash.Resource.Info.actions()
            |> Enum.find(&(to_string(&1.name) == prefix))
            |> case do
              nil -> nil
              found -> found.name
            end

        if resource && action, do: {:ok, resource, question, action}, else: :unknown_target

      _other ->
        :unknown_target
    end
  end

  defp route_kind(%{"kind" => kind} = route) when kind in ["attention", :attention] do
    {:attention, route["target"]}
  end

  defp route_kind(_route), do: :other

  defp ask_judge(resource, question, action, packet, ref) do
    input =
      Ash.ActionInput.for_action(resource, action, %{"input" => packet.payload},
        actor: SystemActor.oban()
      )

    # An instrument that fails — errors or raises, a profile missing its env — is a
    # refusal, never a guess.
    try do
      case Ash.run_action(input) do
        {:ok, answer} ->
          {:answered, answer, ref}

        {:error, error} ->
          {:error, {:judge_failed, question, error}}
      end
    rescue
      error -> {:error, {:judge_failed, question, error}}
    end
  end

  defp string_to_existing(string) do
    full = if String.starts_with?(string, "Elixir."), do: string, else: "Elixir." <> string

    case String.to_existing_atom(full) do
      mod -> if function_exported?(mod, :__info__, 1), do: mod, else: nil
    end
  rescue
    ArgumentError -> nil
  end

  defp ref(route, packet) do
    target = (is_map(route) && Map.get(route, "target")) || nil

    %{
      "kind" => (is_map(route) && Map.get(route, "kind")) || "none",
      "target" => target,
      "request_id" => packet.request_id
    }
  end
end
