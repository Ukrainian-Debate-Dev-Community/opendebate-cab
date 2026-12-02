defmodule Cab.Release do
  @moduledoc """
  Tasks a release runs without Mix, e.g.
  `bin/full eval "Cab.Release.migrate()"`, or to step back before an
  older image runs again,
  `bin/full eval "Cab.Release.rollback(Cab.Repo, 20261203090000)"`
  (every migration from that version on is reverted).
  """
  @app :cab

  def migrate do
    Application.load(@app)

    for repo <- Application.fetch_env!(@app, :ecto_repos) do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end

    :ok
  end

  @doc "Reverts `repo`'s migrations down to (and including) `version`."
  def rollback(repo, version) when is_integer(version) do
    Application.load(@app)
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
    :ok
  end
end
