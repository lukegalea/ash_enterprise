defmodule AshEnterprise.SystemOne.SplitsTest do
  @moduledoc """
  Gate 0 (ADR 0041/0047): the four-way split discipline in code. A learner's
  optimise set never touches the calibration set the claim is earned on; the
  disjointness is checked at partition time and again at publication time.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.SystemOne.Splits

  describe "assign_split/2" do
    test "is deterministic and honours the weights" do
      draws =
        for i <- 1..2_000 do
          Splits.assign_split("verdict-#{i}", salt: "s")
        end

      assert Enum.uniq(draws) |> Enum.sort() == [:calibration, :optimise, :test]
      # The default weights: roughly a quarter optimise, half calibration.
      optimise = Enum.count(draws, &(&1 == :optimise))
      calibration = Enum.count(draws, &(&1 == :calibration))
      assert optimise > 300 and optimise < 700
      assert calibration > 800 and calibration < 1_200
      # Same key, same salt: same split, always.
      assert Splits.assign_split("a", salt: "s") == Splits.assign_split("a", salt: "s")
    end

    test "never draws :audit" do
      draws = for i <- 1..500, do: Splits.assign_split("audit-check-#{i}")
      assert :audit not in draws
    end

    test "raises on a blank key and on invalid weights" do
      assert_raise ArgumentError, ~r/non-empty string/, fn -> Splits.assign_split("") end
      assert_raise ArgumentError, ~r/non-empty string/, fn -> Splits.assign_split(nil) end

      assert_raise ArgumentError, ~r/summing to 100/, fn ->
        Splits.assign_split("a", weights: [optimise: 10, calibration: 10, test: 10])
      end

      assert_raise ArgumentError, ~r/summing to 100/, fn ->
        Splits.assign_split("a", weights: [optimise: -1, calibration: 101, test: 0])
      end
    end

    test "explicit held-out weights carve two splits that cover everything" do
      weights = [optimise: 60, calibration: 40, test: 0]

      draws =
        for i <- 1..1_000 do
          Splits.assign_split("mdm-#{i}", weights: weights)
        end

      assert :test not in draws
      assert Enum.count(draws, &(&1 == :optimise)) > 400
      assert Enum.count(draws, &(&1 == :calibration)) > 200
    end
  end

  describe "split_digest/1" do
    test "is stable over order and duplicates" do
      a = Splits.split_digest(["b", "a", "b"])
      b = Splits.split_digest(["a", "b"])
      assert a == b
      assert String.starts_with?(a, "sha256:")
      assert Splits.split_digest(["a", "b"]) != Splits.split_digest(["a", "c"])
      assert Splits.split_digest([1, 2]) == Splits.split_digest(["1", "2"])
    end
  end

  describe "verify_disjoint/2" do
    test "accepts disjoint sets and names the overlap" do
      assert :ok = Splits.verify_disjoint(["a", "b"], ["c", "d"])
      assert :ok = Splits.verify_disjoint([], ["c"])

      assert {:error, {:split_overlap, ["a", "b"]}} =
               Splits.verify_disjoint(["b", "a", "z"], ["b", "a", "q"])
    end
  end

  describe "partition_eval_pairs/2" do
    test "a legacy unsplit document passes through untouched" do
      pairs = [%{"id" => "1"}, %{"id" => "2"}]
      doc = %{"pairs" => pairs}

      assert {:ok, %{pairs: ^pairs, manifest: nil}} = Splits.partition_eval_pairs(pairs, doc)
    end

    test "an annotated document isolates the calibration split with a manifest" do
      pairs = [
        %{"id" => "o1", "split" => "optimise"},
        %{"id" => "o2", "split" => "optimise"},
        %{"id" => "c1", "split" => "calibration"},
        %{"id" => "c2", "split" => "calibration"},
        %{"id" => "t1", "split" => "test"},
        %{"id" => "a1", "split" => "audit"}
      ]

      doc = %{"pairs" => pairs}

      assert {:ok, %{pairs: calibration, manifest: manifest}} =
               Splits.partition_eval_pairs(pairs, doc)

      assert [%{"id" => "c1"}, %{"id" => "c2"}] = calibration
      assert manifest["disjoint"] == true
      assert manifest["optimise_split_hash"] == Splits.split_digest(["o1", "o2"])
      assert manifest["calibration_split_hash"] == Splits.split_digest(["c1", "c2"])
      assert manifest["test_split_hash"] == Splits.split_digest(["t1"])
      assert manifest["audit_split_hash"] == Splits.split_digest(["a1"])

      assert manifest["counts"] == %{
               "optimise" => 2,
               "calibration" => 2,
               "test" => 1,
               "audit" => 1
             }
    end

    test "document-level optimise ids carve the split out of unannotated pairs" do
      pairs = [%{"id" => "1"}, %{"id" => "2"}, %{"id" => "3"}]
      doc = %{"pairs" => pairs, "optimise_ids" => ["2"]}

      assert {:ok, %{pairs: calibration, manifest: manifest}} =
               Splits.partition_eval_pairs(pairs, doc)

      # The optimise id is carved out of the calibration split.
      assert calibration == [%{"id" => "1"}, %{"id" => "3"}]
      assert manifest["optimise_split_hash"] == Splits.split_digest(["2"])
      assert manifest["calibration_split_hash"] == Splits.split_digest(["1", "3"])
      assert manifest["counts"]["calibration"] == 2
    end

    test "refuses mixed annotations, invalid splits, overlaps and collisions" do
      mixed = [%{"id" => "1", "split" => "optimise"}, %{"id" => "2"}]

      assert {:error, :mixed_split_annotations} =
               Splits.partition_eval_pairs(mixed, %{"pairs" => mixed})

      invalid = [%{"id" => "1", "split" => "training"}]

      assert {:error, {:invalid_split, "training"}} =
               Splits.partition_eval_pairs(invalid, %{"pairs" => invalid})

      overlap = [
        %{"id" => "1", "split" => "optimise"},
        %{"id" => "1", "split" => "calibration"}
      ]

      assert {:error, {:split_overlap, ["1"]}} =
               Splits.partition_eval_pairs(overlap, %{"pairs" => overlap})

      no_calibration = [%{"id" => "1", "split" => "optimise"}]

      assert {:error, :empty_calibration_split} =
               Splits.partition_eval_pairs(no_calibration, %{"pairs" => no_calibration})

      pairs = [%{"id" => "c1", "split" => "calibration"}]
      collision = %{"pairs" => pairs, "optimise_split_hash" => Splits.split_digest(["c1"])}

      assert {:error, :optimise_calibration_hash_collision} =
               Splits.partition_eval_pairs(pairs, collision)
    end
  end

  describe "verify_calibration_run/2" do
    test "passes a run with no split metadata" do
      assert :ok = Splits.verify_calibration_run(nil, nil)
      assert :ok = Splits.verify_calibration_run(%{metrics: %{}}, nil)
    end

    test "refuses a non-disjoint manifest or certification" do
      run = %{metrics: %{"splits" => %{"disjoint" => false}}}
      assert {:error, [finding]} = Splits.verify_calibration_run(run, nil)
      assert finding.finding == :optimise_split_not_disjoint

      certification = %{verification: %{"optimise_split_disjoint" => false}}
      assert {:error, findings} = Splits.verify_calibration_run(nil, certification)
      assert Enum.any?(findings, &(&1.finding == :optimise_split_not_disjoint))
    end

    test "refuses an optimise hash that collides with the calibration split or eval set" do
      hash = "sha256:optimise"

      run = %{
        eval_set_hash: "sha256:eval",
        metrics: %{
          "splits" => %{
            "disjoint" => true,
            "optimise_split_hash" => hash,
            "calibration_split_hash" => hash
          }
        }
      }

      assert {:error, findings} = Splits.verify_calibration_run(run, nil)
      assert Enum.any?(findings, &(&1.finding == :optimise_split_not_disjoint))

      run = %{
        eval_set_hash: hash,
        metrics: %{"splits" => %{"disjoint" => true, "optimise_split_hash" => hash}}
      }

      assert {:error, findings} = Splits.verify_calibration_run(run, nil)
      assert Enum.any?(findings, &(&1.finding == :optimise_split_not_disjoint))

      clean = %{
        eval_set_hash: "sha256:eval",
        metrics: %{"splits" => %{"disjoint" => true, "optimise_split_hash" => hash}}
      }

      assert :ok = Splits.verify_calibration_run(clean, nil)
    end
  end
end
