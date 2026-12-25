defmodule ShotElixir.ReleaseSafetyTest do
  use ExUnit.Case, async: true

  test "no runtime Mix.env() calls exist inside function bodies under lib/" do
    files =
      Path.wildcard("lib/shot_elixir/**/*.ex") ++
        Path.wildcard("lib/shot_elixir_web/**/*.ex")

    refute Enum.empty?(files)

    offenders =
      Enum.flat_map(files, fn file ->
        ast = file |> File.read!() |> Code.string_to_quoted!(file: file)
        find_runtime_mix_env_calls(ast, file)
      end)

    assert offenders == [],
           "Found runtime Mix.env() calls (crash in mix release): #{inspect(offenders)}"
  end

  defp find_runtime_mix_env_calls(ast, file) do
    {_, offenders} =
      Macro.prewalk(ast, [], fn
        {def_kind, _, [_head, [do: body]]} = node, acc when def_kind in [:def, :defp] ->
          {_, hits} =
            Macro.prewalk(body, [], fn
              {{:., meta, [{:__aliases__, _, [:Mix]}, :env]}, _, _} = call, inner_acc ->
                {call, [{file, Keyword.get(meta, :line)} | inner_acc]}

              other, inner_acc ->
                {other, inner_acc}
            end)

          {node, hits ++ acc}

        other, acc ->
          {other, acc}
      end)

    Enum.reverse(offenders)
  end
end
