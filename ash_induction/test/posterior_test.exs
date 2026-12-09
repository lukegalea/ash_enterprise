defmodule AshInduction.PosteriorTest do
  use ExUnit.Case, async: true

  alias AshInduction.Posterior

  test "is numerically stable at extreme scores" do
    posterior = Posterior.compute([%{key: :huge, score: 1.0e308}, %{key: :small, score: 2.0}])

    total = posterior.entries |> Enum.map(& &1.probability) |> Enum.sum()
    assert_in_delta total, 1.0, 1.0e-9
    assert posterior.unknown_share > 0 and posterior.unknown_share < 1
  end

  test "candidates worse than the dummy hand their mass to the out-of-model share" do
    posterior = Posterior.compute([%{key: :bad, score: 100.0}], dummy_score: 50.0)

    assert posterior.calibrated? == false
    assert posterior.unknown_share > 0.5
    assert hd(posterior.entries).dummy? == true
    assert hd(posterior.entries).index == :out_of_model
  end

  test "candidates better than the dummy earn probability mass" do
    posterior = Posterior.compute([%{key: :good, score: 1.0}], dummy_score: 50.0)

    assert posterior.unknown_share < 0.001
    assert hd(posterior.entries).key == :good
  end

  test "an empty candidate list is all out-of-model" do
    posterior = Posterior.compute([])

    assert posterior.unknown_share == 1.0
    assert [%{dummy?: true}] = posterior.entries
  end

  test "refuses a non-positive temperature" do
    assert_raise ArgumentError, ~r/temperature/, fn ->
      Posterior.compute([%{score: 1.0}], temperature: 0)
    end
  end

  test "predict_distribution pools equal predictions and routes errors to out-of-model" do
    candidates = [
      %{key: :c1, score: 10.0},
      %{key: :c2, score: 10.0},
      %{key: :c3, score: 5.0}
    ]

    posterior = Posterior.compute(candidates, dummy_score: 1.0)

    eval_fn = fn
      %{key: :c1} -> {:ok, :a}
      %{key: :c2} -> {:ok, :a}
      %{key: :c3} -> {:error, :boom}
    end

    distribution = Posterior.predict_distribution(posterior, :case, eval_fn)

    total = distribution |> Enum.map(& &1.probability) |> Enum.sum()
    assert_in_delta total, 1.0, 1.0e-9

    # The broken candidate's mass joins the dummy, which already dominates.
    [out_of_model, best] = distribution
    assert best.prediction == :a
    assert best.dummy? == false
    assert best.candidate_indices == [0, 1]

    assert out_of_model.prediction == nil
    assert out_of_model.dummy? == true
    assert out_of_model.candidate_indices == [:out_of_model, 2]
  end

  test "disagreement entropy is 0 for one bucket and grows with a split" do
    candidates = [%{key: :c1, score: 1.0}, %{key: :c2, score: 1.0}]
    posterior = Posterior.compute(candidates, dummy_score: 1_000.0)

    unanimous = Posterior.predict_distribution(posterior, :case, fn _c -> {:ok, :a} end)

    split =
      Posterior.predict_distribution(posterior, :case, fn
        %{key: :c1} -> {:ok, :a}
        _candidate -> {:ok, :b}
      end)

    assert Posterior.disagreement_entropy(unanimous) == 0.0

    split_entropy = Posterior.disagreement_entropy(split)
    assert split_entropy > 0.0
    assert_in_delta split_entropy, :math.log(2), 0.01
  end
end
