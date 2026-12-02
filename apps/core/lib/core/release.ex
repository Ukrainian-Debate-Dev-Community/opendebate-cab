defmodule Core.Release do
  @moduledoc """
  The database tasks a release runs without Mix - a production image
  has no Mix, only `bin/<release> eval "..."`. Each takes the app whose
  repos (its `:ecto_repos`) it works on:

      bin/full eval "Core.Release.migrate(:cab)"
      bin/full eval "Core.Release.rollback(:cab, 20261203090000)"

  `rollback/2` reverts every migration from `version` on, so an older
  image can run again; `migrate/1` brings them back.
  """

  @doc "Runs every pending migration of `app`'s repos."
  def migrate(app) when is_atom(app) do
    for repo <- repos(app) do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end

    :ok
  end

  @doc "Reverts `app`'s migrations down to (and including) `version`."
  def rollback(app, version) when is_atom(app) and is_integer(version) do
    for repo <- repos(app) do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
    end

    :ok
  end

  defp repos(app) do
    Application.load(app)
    Application.fetch_env!(app, :ecto_repos)
  end
end
