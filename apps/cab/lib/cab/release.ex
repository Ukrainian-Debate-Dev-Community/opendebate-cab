defmodule Cab.Release do
  @moduledoc """
  The server's deploy command calls `Cab.Release.migrate()`; the work is
  `Core.Release`'s. This entry point goes once the command calls
  `Core.Release.migrate(:cab)` itself.
  """

  def migrate, do: Core.Release.migrate(:cab)
end
