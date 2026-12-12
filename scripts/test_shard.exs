# Prints the test files for one CI shard, balanced by recorded timings.
#
#   elixir scripts/test_shard.exs SHARD TOTAL [TIMINGS_JSON [LIST_OUT]]
#
# `mix test --partitions` hashes files to partitions and ignores how long
# they take, so one slow partition sets the wall clock. This deals every
# test/**/*_test.exs file longest-first to whichever shard has the least
# recorded time so far (longest-processing-time-first), which keeps the
# slowest shard close to the mean.
#
# TIMINGS_JSON maps file paths to seconds (as the per-host timings formatter
# writes them; see test-timings/README.md). A file with no timing (new, or no
# timings yet) weighs the median; with no timings at all every file weighs
# the same, which deals them round-robin. Every file lands in exactly one
# shard whatever the timings say, because the file list comes from the tree,
# never from the timings.
#
# The plan is a pure function of the tree and the timings file: ties sort by
# path, then by shard number, so the same inputs deal the same files on every
# machine. CI pins the timings to one cache key per run for that reason, and
# each leg writes the digest of the whole plan next to its file list so a
# disagreement between legs is visible in the log and caught by
# scripts/check-shard-coverage.sh.
#
# With LIST_OUT the shard's file list goes to that path and the plan digest
# line to `LIST_OUT.digest`, which the coverage check reads. Without it the
# list is printed on stdout, one path per line.
#
# Plain `elixir`: it runs before anything is compiled.

{shard, total, timings_path, list_path} =
  case System.argv() do
    [shard, total] -> {String.to_integer(shard), String.to_integer(total), nil, nil}
    [shard, total, path] -> {String.to_integer(shard), String.to_integer(total), path, nil}
    [shard, total, path, out] -> {String.to_integer(shard), String.to_integer(total), path, out}
    _ -> raise "usage: elixir scripts/test_shard.exs SHARD TOTAL [TIMINGS_JSON [LIST_OUT]]"
  end

unless total >= 1 and shard in 1..total, do: raise("shard #{shard} is not in 1..#{total}")

timings =
  with path when is_binary(path) <- timings_path,
       {:ok, body} <- File.read(path),
       {:ok, %{} = map} <- JSON.decode(body) do
    map
  else
    _ -> %{}
  end

files = "test/**/*_test.exs" |> Path.wildcard() |> Enum.sort()

known =
  files
  |> Enum.map(&Map.get(timings, &1))
  |> Enum.filter(&is_number/1)
  |> Enum.sort()

default_weight = if known == [], do: 1.0, else: Enum.at(known, div(length(known), 2))

weight = fn file ->
  case Map.get(timings, file) do
    seconds when is_number(seconds) -> seconds
    _ -> default_weight
  end
end

# Deals the files longest-first, each to the least loaded bin; ties go to the
# lowest shard number.
bins =
  files
  |> Enum.sort_by(&{-weight.(&1), &1})
  |> Enum.reduce(Map.new(1..total, fn index -> {index, {0.0, []}} end), fn file, bins ->
    {index, {load, assigned}} =
      Enum.min_by(bins, fn {index, {load, _}} -> {load, index} end)

    Map.put(bins, index, {load + weight.(file), [file | assigned]})
  end)

{load, mine} = Map.fetch!(bins, shard)

# Digest of the whole plan (every shard's sorted list), not just this shard's.
digest =
  bins
  |> Enum.sort_by(&elem(&1, 0))
  |> Enum.map_join("\n", fn {index, {_load, assigned}} ->
    "#{index}: " <> Enum.join(Enum.sort(assigned), ",")
  end)
  |> then(&:crypto.hash(:sha256, &1))
  |> Base.encode16(case: :lower)
  |> binary_part(0, 12)

timings_digest =
  timings
  |> Enum.filter(fn {file, seconds} -> file in files and is_number(seconds) end)
  |> Enum.sort()
  |> inspect(limit: :infinity)
  |> then(&:crypto.hash(:sha256, &1))
  |> Base.encode16(case: :lower)
  |> binary_part(0, 12)

summary =
  "shard #{shard}/#{total}: #{length(mine)} of #{length(files)} files, " <>
    "~#{round(load)}s recorded (#{length(known)} files have timings)"

IO.puts(:stderr, summary)
IO.puts(:stderr, "plan #{digest} (timings #{timings_digest}, total #{total})")

sorted = Enum.sort(mine)

case list_path do
  nil ->
    Enum.each(sorted, &IO.puts/1)

  path ->
    File.write!(path, Enum.map_join(sorted, "", &(&1 <> "\n")))

    File.write!(
      path <> ".digest",
      "shard=#{shard} total=#{total} plan=#{digest} timings=#{timings_digest}\n"
    )
end