defmodule Mix.Tasks.Cab.BackfillEvents do
  @shortdoc "Records lifecycle facts for events that predate them"
  @moduledoc """
  One-off: every event row gets its name, start, room count, finish
  and winner recorded from one engine read (see
  `Cab.Events.backfill/1`). Safe to re-run.

      mix cab.backfill_events
  """
  use Mix.Task

  @requirements ["app.start"]

  @impl true
  def run(_args) do
    events = Cab.Repo.all(Cab.Events.Event) |> Cab.Repo.preload(:club)

    for event <- events do
      case Cab.Events.backfill(event) do
        :ok -> Mix.shell().info("recorded #{event.uuid}")
        {:error, message} -> Mix.shell().error("skipped #{event.uuid}: #{inspect(message)}")
      end
    end
  end
end
