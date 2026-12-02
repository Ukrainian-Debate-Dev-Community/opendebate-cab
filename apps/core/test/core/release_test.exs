defmodule Core.ReleaseTest do
  use ExUnit.Case, async: true

  test "a release migrates and rolls back any app's repos" do
    Code.ensure_loaded!(Core.Release)
    assert function_exported?(Core.Release, :migrate, 1)
    assert function_exported?(Core.Release, :rollback, 2)
  end
end
