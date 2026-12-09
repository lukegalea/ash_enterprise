defmodule AshEnterprise.SystemOne.Splits do
  @moduledoc """
  The four-way split discipline of ADR 0041 / ADR 0047: everything a learner
  can touch (`optimise`), everything a calibration claim is earned on
  (`calibration`), everything held back (`test`), and everything drawn for
  random audit (`audit`) are disjoint by construction, and the disjointness
  is carried with the artifacts it protects.

  Two enforcement points:

    * `partition_eval_pairs/2` — an eval-set document's pairs are partitioned
      before they calibrate anything. Legacy documents (no split annotations,
      no optimise markers) pass through untouched; documents that declare
      splits get their calibration split isolated, an optimise/calibration
      overlap refused, and a manifest for `record_run/2` to store.
    * `verify_calibration_run/2` — at publication time (ADR 0041), a run
      whose manifest says non-disjoint, or whose optimise hash collides with
      its calibration split or its own eval set, is refused alongside the
      package verifier's findings. (The MDM proposal path's held-out verdict
      split is `ash_mdm`'s own — `AshMdm.Tuning.Split` — not this module's.)

  `:audit` is never assigned by `assign_split/2`: audit membership comes
  only from audit sampling, never from a hash draw.

  # GAP: 4-way split tracking and optimise-vs-calibration disjointness
  # belong in ash_judgments (Calibration.Fragment, Calibration.SampleFragment,
  # Calibration.verify/3) — see docs/plans/ash-induction.md §Gate 0. This host
  # module is the interim; a row in docs/UPSTREAM-EXCEPTIONS.md records the
  # exit.
  """

  @splits [:optimise, :calibration, :test, :audit]

  @default_weights [optimise: 25, calibration: 50, test: 25]

  @type split() :: :optimise | :calibration | :test | :audit

  @doc "The splits the discipline recognises."
  @spec valid_splits() :: [split()]
  def valid_splits, do: @splits

  @doc """
  Deterministically assigns a string key to a split by a salted SHA-256 draw
  over cumulative weights (defaults: 25 optimise / 50 calibration / 25 test).

  Raises `ArgumentError` for a blank key or weights that are not three
  non-negative integers summing to 100. `:audit` is never drawn.
  """
  @spec assign_split(term(), keyword()) :: :optimise | :calibration | :test
  def assign_split(key, opts \\ [])

  def assign_split(key, opts) when is_binary(key) and key != "" do
    salt = Keyword.get(opts, :salt, "default")
    weights = Keyword.get(opts, :weights, @default_weights)
    validate_weights!(weights)

    bucket =
      :crypto.hash(:sha256, salted(key, salt))
      |> :binary.decode_unsigned()
      |> rem(100)

    weights
    |> cumulative()
    |> Enum.find(:test, fn {_split, upper} -> bucket < upper end)
    |> elem(0)
  end

  def assign_split(key, _opts) when is_atom(key) and not is_nil(key),
    do: assign_split(Atom.to_string(key), [])

  def assign_split(key, _opts),
    do: raise(ArgumentError, "split key must be a non-empty string, got #{inspect(key)}")

  defp validate_weights!(weights) do
    splits = Keyword.keys(weights)

    valid =
      Enum.sort(splits) == [:calibration, :optimise, :test] and
        Enum.all?(weights, fn {_split, weight} -> is_integer(weight) and weight >= 0 end) and
        Enum.sum(Keyword.values(weights)) == 100

    unless valid do
      raise ArgumentError,
            "split weights must be non-negative integers for :optimise, :calibration and " <>
              ":test summing to 100, got #{inspect(weights)}"
    end
  end

  defp cumulative(weights) do
    {mapped, _total} =
      Enum.map_reduce(weights, 0, fn {split, weight}, acc ->
        upper = acc + weight
        {{split, upper}, upper}
      end)

    mapped
  end

  defp salted(key, salt), do: :crypto.hash(:sha256, salt <> ":" <> key)

  @doc """
  A stable digest over a set of ids: `"sha256:" <> hex` of the sorted unique
  stringified ids, newline-joined. Two disjoint sets share a digest only if
  they hold the same ids.
  """
  @spec split_digest(Enum.t()) :: String.t()
  def split_digest(ids) do
    payload =
      ids
      |> Enum.map(&to_string/1)
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.join("\n")

    "sha256:" <> Base.encode16(:crypto.hash(:sha256, payload), case: :lower)
  end

  @doc """
  `:ok` when the two id sets share nothing, `{:error, {:split_overlap, ids}}`
  (sorted) when they intersect.
  """
  @spec verify_disjoint(Enum.t(), Enum.t()) :: :ok | {:error, {:split_overlap, [String.t()]}}
  def verify_disjoint(optimise_ids, calibration_ids) do
    overlap =
      MapSet.new(optimise_ids, &to_string/1)
      |> MapSet.intersection(MapSet.new(calibration_ids, &to_string/1))
      |> MapSet.to_list()
      |> Enum.sort()

    if overlap == [], do: :ok, else: {:error, {:split_overlap, overlap}}
  end

  @doc """
  Partitions an eval-set document's raw pairs into the calibration split,
  with a manifest describing the whole four-way partition.

    * No pair annotated and no optimise marker in the document: a legacy
      unsplit document — every pair passes, no manifest.
    * Some pairs annotated and some not: `{:error, :mixed_split_annotations}`.
    * An annotation outside the four splits: `{:error, {:invalid_split, value}}`.
    * An id in both `optimise` and `calibration`: `{:error, {:split_overlap, ids}}`.
    * A document-level `optimise_split_hash` equal to the calibration
      split's digest (or, transitively, equal to a supplied
      `eval_set_hash`): `{:error, :optimise_calibration_hash_collision}`.
    * Split annotations with an empty calibration split:
      `{:error, :empty_calibration_split}`.

  Returns `{:ok, %{pairs: calibration_pairs, manifest: manifest | nil}}`.
  """
  @spec partition_eval_pairs([map()], map()) ::
          {:ok, %{pairs: [map()], manifest: map() | nil}} | {:error, term()}
  def partition_eval_pairs(pairs, doc) when is_list(pairs) and is_map(doc) do
    annotated = Enum.filter(pairs, &(is_map(&1) and is_binary(&1["split"])))

    cond do
      annotated == [] and no_optimise_markers?(doc) ->
        {:ok, %{pairs: pairs, manifest: nil}}

      annotated != [] and length(annotated) != length(pairs) ->
        {:error, :mixed_split_annotations}

      true ->
        partition_annotated(pairs, annotated, doc)
    end
  end

  defp no_optimise_markers?(doc),
    do: is_nil(doc["optimise_split_hash"]) and is_nil(doc["optimise_ids"])

  defp partition_annotated(pairs, annotated, doc) do
    with :ok <- validate_annotations(annotated),
         optimise_ids = optimise_ids(annotated, doc),
         calibration_pairs = calibration_pairs(pairs, annotated, doc),
         :ok <- if(calibration_pairs == [], do: {:error, :empty_calibration_split}, else: :ok),
         calibration_ids = Enum.map(calibration_pairs, &pair_id/1),
         :ok <- verify_disjoint(optimise_ids, calibration_ids),
         calibration_hash = split_digest(calibration_ids),
         optimise_hash = optimise_hash(optimise_ids, doc),
         :ok <- collision_check(optimise_hash, calibration_hash) do
      manifest = %{
        "disjoint" => true,
        "calibration_split_hash" => calibration_hash,
        "optimise_split_hash" => optimise_hash,
        "test_split_hash" => maybe_digest(annotated, "test"),
        "audit_split_hash" => maybe_digest(annotated, "audit"),
        "counts" => %{
          "optimise" =>
            length(annotated_pairs(annotated, "optimise")) + length(doc["optimise_ids"] || []),
          "calibration" => length(calibration_pairs),
          "test" => length(annotated_pairs(annotated, "test")),
          "audit" => length(annotated_pairs(annotated, "audit"))
        }
      }

      {:ok, %{pairs: calibration_pairs, manifest: manifest}}
    end
  end

  defp validate_annotations(annotated) do
    Enum.find_value(annotated, :ok, fn pair ->
      if pair["split"] in valid_splits_string(),
        do: :ok,
        else: {:error, {:invalid_split, pair["split"]}}
    end)
  end

  defp valid_splits_string, do: Enum.map(@splits, &Atom.to_string(&1))

  defp optimise_ids(annotated, doc),
    do: ids_of(annotated, "optimise") ++ Enum.map(doc["optimise_ids"] || [], &to_string/1)

  defp ids_of(annotated, split) do
    annotated
    |> annotated_pairs(split)
    |> Enum.map(&pair_id/1)
  end

  defp annotated_pairs(annotated, split),
    do: Enum.filter(annotated, &(&1["split"] == split))

  defp calibration_pairs(pairs, annotated, _doc) when annotated != [] do
    Enum.filter(pairs, &(is_map(&1) and &1["split"] == "calibration"))
  end

  # Document-level optimise markers only: every pair that is not carved out
  # for optimise is calibration.
  defp calibration_pairs(pairs, [], doc) do
    excluded = MapSet.new(doc["optimise_ids"] || [], &to_string/1)
    Enum.reject(pairs, &(is_map(&1) and MapSet.member?(excluded, pair_id(&1))))
  end

  defp pair_id(pair), do: to_string(pair["id"] || pair["observation_id"] || pair_hash(pair))

  defp pair_hash(pair),
    do: Base.encode16(:crypto.hash(:sha256, Jason.encode!(pair)), case: :lower)

  defp optimise_hash(optimise_ids, doc) do
    doc["optimise_split_hash"] || if optimise_ids == [], do: nil, else: split_digest(optimise_ids)
  end

  defp collision_check(optimise_hash, calibration_hash)
  defp collision_check(nil, _calibration_hash), do: :ok

  defp collision_check(optimise_hash, calibration_hash) when optimise_hash == calibration_hash,
    do: {:error, :optimise_calibration_hash_collision}

  defp collision_check(_optimise_hash, _calibration_hash), do: :ok

  defp maybe_digest(annotated, split) do
    ids = ids_of(annotated, split)
    if ids == [], do: nil, else: split_digest(ids)
  end

  @doc """
  Publication-time split findings for a calibration run and its
  certification row: the run's own manifest must claim disjointness, and a
  declared optimise hash must not collide with the calibration split or with
  the run's eval-set hash.

  Returns `:ok` or `{:error, [finding]}` — shaped like the package
  verifier's findings, so `BandTablePublication` can fold them into the same
  `{:error, {:not_verified, findings}}` refusal.
  """
  @spec verify_calibration_run(term(), term()) :: :ok | {:error, [map()]}
  def verify_calibration_run(run, certification) do
    run_splits = get_in(run || %{}, [Access.key(:metrics, %{}), "splits"]) || %{}
    cert_verification = (certification && Map.get(certification, :verification)) || %{}

    findings = [
      disjoint_findings(run_splits, cert_verification),
      collision_findings(run_splits, run, cert_verification)
    ]

    findings = List.flatten(Enum.reject(findings, &is_nil/1))

    if findings == [], do: :ok, else: {:error, findings}
  end

  defp disjoint_findings(run_splits, cert_verification) do
    if run_splits["disjoint"] == false or cert_verification["optimise_split_disjoint"] == false do
      %{
        finding: :optimise_split_not_disjoint,
        message: "optimise and calibration splits are marked non-disjoint"
      }
    end
  end

  defp collision_findings(run_splits, run, cert_verification) do
    optimise_hash = run_splits["optimise_split_hash"] || cert_verification["optimise_split_hash"]

    collides? =
      is_binary(optimise_hash) and optimise_hash != "" and
        (optimise_hash == run_splits["calibration_split_hash"] or
           optimise_hash == Map.get(run || %{}, :eval_set_hash))

    if collides? do
      %{
        finding: :optimise_split_not_disjoint,
        message: "optimise_split_hash collides with the calibration split or eval_set_hash"
      }
    end
  end
end
