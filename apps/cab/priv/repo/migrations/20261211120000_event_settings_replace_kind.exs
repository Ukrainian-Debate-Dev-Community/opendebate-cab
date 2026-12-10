defmodule Cab.Repo.Migrations.EventSettingsReplaceKind do
  @moduledoc """
  An event is an event: the kind (spar | tournament) goes, and what it
  decided becomes two settings of the event.

  - `rated`: no | requested | yes. A head asks for it; a platform admin
    approves (the engine's `is_ranked` follows) or declines.
  - `guests`: guests may register. A rated event (or one asking to be)
    takes only signed-in people (the `guests_not_rated` check).

  A tournament was rated: it becomes rated, without guests.
  """
  use Ecto.Migration

  def up do
    alter table(:events) do
      add :rated, :string, null: false, default: "no"
      add :guests, :boolean, null: false, default: true
    end

    execute "UPDATE events SET rated = 'yes', guests = false WHERE kind = 'tournament'"

    create constraint(:events, :rated_known, check: "rated IN ('no', 'requested', 'yes')")
    create constraint(:events, :guests_not_rated, check: "rated = 'no' OR NOT guests")
    # the admin's queue of requests
    create index(:events, [:rated],
             where: "rated = 'requested'",
             name: :events_rated_requested_index
           )

    drop constraint(:events, :kind_known)

    alter table(:events) do
      remove :kind
    end
  end

  def down do
    alter table(:events) do
      add :kind, :string, null: false, default: "spar"
    end

    execute "UPDATE events SET kind = 'tournament' WHERE rated = 'yes'"
    create constraint(:events, :kind_known, check: "kind IN ('spar', 'tournament')")

    drop index(:events, [:rated], name: :events_rated_requested_index)
    drop constraint(:events, :guests_not_rated)
    drop constraint(:events, :rated_known)

    alter table(:events) do
      remove :guests
      remove :rated
    end
  end
end
