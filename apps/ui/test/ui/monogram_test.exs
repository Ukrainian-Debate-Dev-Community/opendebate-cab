defmodule Ui.MonogramTest do
  @moduledoc "The tab icon's monogram: the script letters as paths, a plain face for the rest."
  use ExUnit.Case, async: true

  alias Ui.Monogram

  test "the script letters are drawn as paths on the violet square" do
    svg = Monogram.svg("c")
    assert svg =~ ~r{^<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">}
    assert svg =~ ~s(<rect class="bg" width="64" height="64" rx="14" fill="#5e2a84"/>)
    assert svg =~ "prefers-color-scheme: dark"
    assert length(Regex.scan(~r/<path /, svg)) == 1
    refute svg =~ "<text"

    assert length(Regex.scan(~r/<path /, Monogram.svg("UA"))) == 2
    refute svg =~ "<circle"
  end

  test "the live version carries the gold dot over the letters" do
    svg = Monogram.svg("c", dot: true)
    assert svg =~ ~r{</g><circle [^>]*fill="#e2a23a"[^>]*/></svg>$}
  end

  test "letters fit inside the square" do
    for text <- ["c", "UA", "Wm", "gj", "10"] do
      [_, tx, ty, scale] =
        Regex.run(~r/translate\(([\d.-]+) ([\d.-]+)\) scale\(([\d.]+) /, Monogram.svg(text))

      assert String.to_float(scale) > 0
      assert String.to_float(tx) |> abs() < 64
      assert String.to_float(ty) > 0
    end
  end

  test "a name the script cannot draw falls back to two plain letters, escaped" do
    # "Ukr" in Cyrillic
    ukr = List.to_string([0x0423, 0x043A, 0x0440])
    refute Monogram.script?(ukr)
    svg = Monogram.svg(ukr)
    assert svg =~ ">" <> String.slice(ukr, 0, 2) <> "</text>"
    refute svg =~ "<path"

    assert Monogram.svg("<&") =~ "&lt;&amp;</text>"
  end

  test "initials are a name's first two letters or digits" do
    assert Monogram.initials("UAdebate") == "UA"
    assert Monogram.initials("  Riverside Debate Club") == "Ri"
    assert Monogram.initials("A-1 club") == "A1"
    assert Monogram.initials("") == ""
  end
end
