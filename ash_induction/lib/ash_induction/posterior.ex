defmodule AshInduction.Posterior do
  @moduledoc """
  A Boltzmann (softmax) pseudo-posterior over ranked candidates, with a
  synthetic out-of-model program at a constant score.

  This is the pure-Elixir port of AlexNot's `bayes_posterior.py`: each
  candidate's weight is `exp(-score / temperature)` over the ranked top-k,
  plus one dummy entry — "none of the above" — so probability mass that no
  candidate deserves lands somewhere visible instead of being silently
  spread over bad candidates.

  **`calibrated?` is always `false`.** The raw MDL softmax is an advisory
  ordering, not a probability distribution: it is uncalibrated until a host
  earns calibration on a disjoint held-out split. Never gate, filter or
  authorize on these numbers.
  """

  defstruct [:calibrated?, :temperature, :dummy_score, :entries, :unknown_share]

  @typedoc """
  One entry: a ranked candidate (`dummy?: false`) or the synthetic
  out-of-model program (`index: :out_of_model`, `candidate: nil`).
  """
  @type entry() :: %{
          required(:index) => non_neg_integer() | :out_of_model,
          required(:candidate) => term(),
          required(:key) => term(),
          required(:score) => float(),
          required(:dummy?) => boolean(),
          required(:probability) => float()
        }

  @type t() :: %__MODULE__{
          calibrated?: false,
          temperature: number(),
          dummy_score: number(),
          entries: [entry()],
          unknown_share: float()
        }

  @defaults [top_k: 20, temperature: 1.0, dummy_score: 50.0]

  @doc """
  Computes the posterior over ranked results (anything exposing `:score`, and
  optionally `:candidate` and `:key` — structs and maps both work).

  The dummy entry's `score` is `:dummy_score`; a candidate whose score beats
  it earns probability mass, and a candidate space that cannot beat chance
  hands most mass to the out-of-model share — the honest reading of "my model
  has nothing to say here".

  Raises `ArgumentError` when `:temperature <= 0` or an entry has no numeric
  `:score`.
  """
  @spec compute([term()], keyword()) :: t()
  def compute(ranked_results, opts \\ []) do
    opts = Keyword.validate!(opts, @defaults)
    temperature = Keyword.fetch!(opts, :temperature)

    unless temperature > 0 do
      raise ArgumentError, "temperature must be > 0, got #{inspect(temperature)}"
    end

    top_k = Keyword.fetch!(opts, :top_k)
    dummy_score = Keyword.fetch!(opts, :dummy_score) * 1.0

    real =
      ranked_results
      |> Enum.take(top_k)
      |> Enum.with_index()
      |> Enum.map(fn {entry, index} ->
        score = score_of(entry, index)

        %{
          index: index,
          candidate: entry,
          key: entry_key(entry),
          score: score * 1.0,
          dummy?: false
        }
      end)

    dummy = %{
      index: :out_of_model,
      candidate: nil,
      key: :out_of_model,
      score: dummy_score,
      dummy?: true
    }

    all = real ++ [dummy]

    # Log-sum-exp stabilization: subtracting the minimum keeps the largest
    # weight at exactly 1.0, so the sum can never underflow to zero.
    min_score = all |> Enum.map(& &1.score) |> Enum.min()

    entries =
      all
      |> Enum.map(&Map.put(&1, :weight, :math.exp(-(&1.score - min_score) / temperature)))
      |> then(fn weighted ->
        total = weighted |> Enum.map(& &1.weight) |> Enum.sum()

        Enum.map(weighted, &Map.put(&1, :probability, &1.weight / total))
      end)
      |> Enum.sort_by(&(-&1.probability))

    unknown_share = entries |> Enum.find(& &1.dummy?) |> Map.fetch!(:probability)

    %__MODULE__{
      calibrated?: false,
      temperature: temperature,
      dummy_score: dummy_score,
      entries: entries,
      unknown_share: unknown_share
    }
  end

  @doc """
  Pools the posterior's probability mass into the distinct predictions the
  candidates make about one case, via `eval_fn.(candidate)` returning
  `{:ok, prediction}` or `{:error, term}`.

  Candidates that error contribute their mass to the out-of-model bucket —
  a broken candidate is "none of the above", never a silent drop. Returns
  one map per bucket, best-probability first, each with `:prediction`
  (`nil` for out-of-model), `:probability`, `:dummy?` and
  `:candidate_indices`.
  """
  @spec predict_distribution(t(), term(), (term() -> {:ok, term()} | {:error, term()})) :: [
          %{
            required(:prediction) => term(),
            required(:probability) => float(),
            required(:dummy?) => boolean(),
            required(:candidate_indices) => [non_neg_integer() | :out_of_model]
          }
        ]
  def predict_distribution(posterior, _case_item, eval_fn) do
    posterior.entries
    |> Enum.map_reduce([], fn entry, buckets ->
      {prediction, dummy?} =
        if entry.dummy? do
          {nil, true}
        else
          case eval_fn.(entry.candidate) do
            {:ok, pred} -> {pred, false}
            {:error, _reason} -> {nil, true}
          end
        end

      # Errored real candidates keep their index for traceability; the mass
      # and the bucket are out-of-model either way.
      index = entry.index
      key = {prediction, dummy?}

      buckets =
        case Enum.find_index(buckets, fn bucket -> bucket.key == key end) do
          nil ->
            buckets ++
              [
                %{
                  key: key,
                  prediction: prediction,
                  dummy?: dummy?,
                  probability: entry.probability,
                  indices: [index]
                }
              ]

          i ->
            List.update_at(buckets, i, fn bucket ->
              %{
                bucket
                | probability: bucket.probability + entry.probability,
                  indices: bucket.indices ++ [index]
              }
            end)
        end

      {entry, buckets}
    end)
    |> elem(1)
    |> Enum.map(fn bucket ->
      %{
        prediction: bucket.prediction,
        probability: bucket.probability,
        dummy?: bucket.dummy?,
        candidate_indices: bucket.indices
      }
    end)
    |> Enum.sort_by(&(-&1.probability))
  end

  @doc """
  Shannon entropy of a distribution's bucket probabilities, in nats: `0.0`
  when all mass sits in one bucket, larger the more the candidates disagree.
  """
  @spec disagreement_entropy([map()]) :: float()
  def disagreement_entropy(buckets) do
    buckets
    |> Enum.map(& &1.probability)
    |> Enum.reject(&(&1 in [0.0, 0]))
    |> Enum.reduce(0.0, fn p, acc -> acc - p * :math.log(p) end)
  end

  defp score_of(entry, index) do
    score = Map.get(entry, :score)

    unless is_number(score) do
      raise ArgumentError,
            "ranked result at index #{inspect(index)} has no numeric :score, got #{inspect(score)}"
    end

    score
  end

  defp entry_key(entry), do: Map.get(entry, :key)
end
