defmodule Cab.Repo.Migrations.SessionsBecomeEvents do
  @moduledoc """
  cab follows the engine, which speaks of events: the sessions table
  becomes events, every session_id becomes event_id, and each index,
  key, constraint and the id sequence take the new names. An event has
  a kind - a spar (a club's practice night, one round) or a tournament.
  users.avatar_url goes: cab never showed it (avatars are initials) and
  stopped writing it (a long Google picture address broke sign-in).

  Renames only move names (no data is rewritten); each named object is
  renamed only when it exists under its old name, so a database whose
  names differ still migrates. Reversible, except avatar_url's values.
  """
  use Ecto.Migration

  @children ~w(registrations links invitations short_links)

  # {old, new} index names (a primary key's index follows its constraint)
  @indexes [
    {"sessions_uuid_index", "events_uuid_index"},
    {"sessions_club_id_index", "events_club_id_index"},
    {"sessions_club_id_finished_at_index", "events_club_id_finished_at_index"},
    {"registrations_session_id_user_id_index", "registrations_event_id_user_id_index"},
    {"invitations_session_id_user_id_index", "invitations_event_id_user_id_index"},
    {"links_session_id_index", "links_event_id_index"},
    {"short_links_session_id_index", "short_links_event_id_index"}
  ]

  # {table (after the rename), old, new} constraint names
  @constraints [
    {"events", "sessions_pkey", "events_pkey"},
    {"events", "sessions_club_id_fkey", "events_club_id_fkey"},
    {"events", "sessions_opened_by_user_id_fkey", "events_opened_by_user_id_fkey"},
    {"registrations", "registrations_session_id_fkey", "registrations_event_id_fkey"},
    {"invitations", "invitations_session_id_fkey", "invitations_event_id_fkey"},
    {"links", "links_session_id_fkey", "links_event_id_fkey"},
    {"short_links", "short_links_session_id_fkey", "short_links_event_id_fkey"}
  ]

  def up do
    rename table(:sessions), to: table(:events)
    for child <- @children, do: rename(table(child), :session_id, to: :event_id)

    execute "ALTER SEQUENCE IF EXISTS sessions_id_seq RENAME TO events_id_seq"
    for {table, old, new} <- @constraints, do: execute(rename_constraint(table, old, new))
    for {old, new} <- @indexes, do: execute("ALTER INDEX IF EXISTS #{old} RENAME TO #{new}")

    alter table(:events) do
      add :kind, :string, null: false, default: "spar"
    end

    create constraint(:events, :kind_known, check: "kind IN ('spar', 'tournament')")

    alter table(:users) do
      remove :avatar_url
    end
  end

  def down do
    alter table(:users) do
      add :avatar_url, :string
    end

    drop constraint(:events, :kind_known)

    alter table(:events) do
      remove :kind
    end

    for {old, new} <- @indexes, do: execute("ALTER INDEX IF EXISTS #{new} RENAME TO #{old}")

    for {table, old, new} <- @constraints,
        do: execute(rename_constraint(table, new, old))

    execute "ALTER SEQUENCE IF EXISTS events_id_seq RENAME TO sessions_id_seq"

    for child <- @children, do: rename(table(child), :event_id, to: :session_id)
    rename table(:events), to: table(:sessions)
  end

  # Postgres has no RENAME CONSTRAINT IF EXISTS: look first
  defp rename_constraint(table, old, new) do
    """
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM pg_constraint WHERE conname = '#{old}') THEN
        ALTER TABLE #{table} RENAME CONSTRAINT #{old} TO #{new};
      END IF;
    END $$
    """
  end
end
