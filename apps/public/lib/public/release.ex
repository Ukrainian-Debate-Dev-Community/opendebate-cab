defmodule Public.Release do
  @moduledoc """
  The server's deploy command calls `Public.Release.migrate()`; the work is
  `Core.Release`'s. This entry point goes once the command calls
  `Core.Release.migrate(:public)` itself.
  """

  def migrate, do: Core.Release.migrate(:public)
end
