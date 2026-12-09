defmodule AshInduction.TestFixtures do
  @moduledoc """
  Shared fixtures for the package tests: a two-choice candidate space whose
  targets are case 0 -> :y and case 1 -> :z, so no single flip from the root
  solves both — the solution must be recombined from two per-case champions.
  """

  defmodule ChoiceSpace do
    @behaviour AshInduction.Space

    @terms [:x, :y, :z]

    @impl true
    def root(_context), do: %{choices: [:x, :x], junk: 0}

    @impl true
    def canonical_key(candidate), do: candidate.choices

    @impl true
    def valid?(candidate, _context),
      do: length(candidate.choices) == 2 and Enum.all?(candidate.choices, &(&1 in @terms))

    @impl true
    def evaluate(candidate, case_index, _context),
      do: {:ok, Enum.at(candidate.choices, case_index)}

    @impl true
    def complexity(candidate, _context), do: 5.0 * candidate.junk
  end

  # The same space, but it refuses one specific candidate so the
  # invalid-refusal path (counted, never executed) is exercised for real.
  defmodule RigidSpace do
    @behaviour AshInduction.Space

    @impl true
    def root(_context), do: %{choices: [:x, :x], junk: 0}

    @impl true
    def canonical_key(candidate), do: candidate.choices

    @impl true
    def valid?(%{choices: [:y, :x]}, _context), do: false
    def valid?(_candidate, _context), do: true

    @impl true
    def evaluate(candidate, case_index, _context),
      do: {:ok, Enum.at(candidate.choices, case_index)}

    @impl true
    def complexity(candidate, _context), do: 5.0 * candidate.junk
  end

  defmodule TargetScorer do
    @behaviour AshInduction.Scorer

    @impl true
    def score_case(prediction, case_index, _context) do
      target = if case_index == 0, do: :y, else: :z
      if prediction == target, do: 0, else: 1
    end
  end

  defmodule NegativeScorer do
    @behaviour AshInduction.Scorer

    @impl true
    def score_case(_prediction, _case_index, _context), do: -1
  end

  # Deterministic one-flip-per-parent mutations (rng-threaded, so different
  # seeds explore differently).
  defmodule Mutator do
    @behaviour AshInduction.Proposer

    @terms [:x, :y, :z]

    @impl true
    def name, do: :mutate

    @impl true
    def propose(parents, _cases, _context, rng) do
      Enum.flat_map_reduce(parents, rng, fn parent, acc ->
        {pos, acc} = :rand.uniform_s(2, acc)
        {term_idx, acc} = :rand.uniform_s(3, acc)
        term = Enum.at(@terms, term_idx - 1)
        choices = List.replace_at(parent.candidate.choices, pos - 1, term)
        {[%{choices: choices, junk: parent.candidate.junk}], acc}
      end)
    end
  end

  # Same mutations, but every child carries one more unit of junk, so
  # complexity grows every generation until the islands prune them all.
  defmodule JunkMutator do
    @behaviour AshInduction.Proposer

    @terms [:x, :y, :z]

    @impl true
    def name, do: :junk_mutate

    @impl true
    def propose(parents, _cases, _context, rng) do
      candidates =
        for parent <- parents,
            {current, pos} <- Enum.with_index(parent.candidate.choices),
            term <- @terms,
            term != current do
          %{
            choices: List.replace_at(parent.candidate.choices, pos, term),
            junk: parent.candidate.junk + 1
          }
        end

      {candidates, rng}
    end
  end

  # Recombination only: for parents i < j, children take the first case from
  # one parent and the second from the other, in both orders. Without diverse
  # parents it proposes nothing new.
  defmodule Crosser do
    @behaviour AshInduction.Proposer

    @impl true
    def name, do: :cross

    @impl true
    def propose(parents, _cases, _context, rng) do
      children =
        for {p1, i} <- Enum.with_index(parents),
            {p2, j} <- Enum.with_index(parents),
            j > i do
          [
            %{
              choices: [hd(p1.candidate.choices), List.last(p2.candidate.choices)],
              junk: max(p1.candidate.junk, p2.candidate.junk)
            },
            %{
              choices: [hd(p2.candidate.choices), List.last(p1.candidate.choices)],
              junk: max(p1.candidate.junk, p2.candidate.junk)
            }
          ]
        end

      {List.flatten(children), rng}
    end
  end

  # Always proposes the four single flips of the root, no matter what the
  # parents are. Seeds diversity once; afterwards every proposal deduplicates.
  defmodule RootFlips do
    @behaviour AshInduction.Proposer

    @impl true
    def name, do: :root_flips

    @impl true
    def propose(_parents, _cases, _context, rng) do
      candidates =
        for [first, second] <- [[:y, :x], [:z, :x], [:x, :y], [:x, :z]] do
          %{choices: [first, second], junk: 0}
        end

      {candidates, rng}
    end
  end

  defmodule Crasher do
    @behaviour AshInduction.Proposer

    @impl true
    def name, do: :crasher

    @impl true
    def propose(_parents, _cases, _context, _rng), do: raise("boom")
  end

  defmodule BadShape do
    @behaviour AshInduction.Proposer

    @impl true
    def name, do: :bad_shape

    @impl true
    def propose(_parents, _cases, _context, _rng), do: :not_a_list
  end
end
