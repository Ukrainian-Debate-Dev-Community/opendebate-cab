defmodule Cab.Events.Event do
  use Ecto.Schema
  import Ecto.Changeset

  # an event is an event: no kinds; its settings say how it runs
  @rated ~w(no requested yes)

  @doc "An event's rating states: no, requested (a head asked), yes (an admin approved)."
  def rated_states, do: @rated

  schema "events" do
    field :uuid, Ecto.UUID
    # counts toward ratings: no | requested | yes (the rated_known
    # check). A head asks, a platform admin approves - then the
    # engine's is_ranked is set (Cab.Events.approve_rated/2)
    field :rated, :string, default: "no"
    # guests may register; never while rated or asking to be (the
    # guests_not_rated check)
    field :guests, :boolean, default: true
    # engine owns the debate data; the gateway owns the registration
    # window (scheduled_at, signups_closed_at) and the lifecycle facts
    # it performs itself (below).
    field :engine_event_id, :integer
    field :engine_round_id, :integer
    # the debate format (Cab.Format key): fixed when the event opens
    field :format, :string, default: "bp"
    field :scheduled_at, :utc_datetime
    field :signups_closed_at, :utc_datetime
    # the allocator draft: slot key => participant id (see Cab.Events.place/3)
    field :draft_allocation, :map, default: %{}
    # the draft's room count set by hand; nil = automatic (see
    # Cab.Events.rooms_for/2)
    field :draft_rooms, :integer
    # the head's cap on sign-ups; nil = no limit (see
    # Cab.Events.claim_place/2). signups_count is cab's record of the
    # engine's sign-ups, for lists (Cab.Events.full?/1)
    field :max_participants, :integer
    field :signups_count, :integer, default: 0
    # lifecycle facts recorded when cab performs them (lists read these,
    # never the engine): see Cab.Events.stage_of/1
    field :name, :string
    field :started_at, :utc_datetime
    field :rooms_count, :integer, default: 0
    field :room_ids, {:array, :integer}, default: []
    field :finished_at, :utc_datetime
    field :winner_name, :string
    field :winner_user_ids, {:array, :integer}, default: []

    belongs_to :club, Cab.Clubs.Club
    belongs_to :opened_by_user, Cab.Accounts.User

    timestamps(type: :utc_datetime)
  end

  # all fields are server-derived; nothing is cast from params
  def changeset(event) do
    event
    |> change()
    |> validate_required([:engine_event_id])
    |> validate_inclusion(:format, Cab.Format.keys())
    |> check_constraint(:format, name: :format_known)
    |> validate_inclusion(:rated, @rated)
    |> check_constraint(:rated, name: :rated_known)
    |> no_guests_when_rated()
    |> check_constraint(:guests, name: :guests_not_rated)
    |> validate_limit()
    |> put_uuid()
    |> unique_constraint(:uuid)
  end

  @doc "The head sets or clears the participant limit (`Cab.Events.set_max_participants/2`)."
  def limit_changeset(event, max_participants) do
    event
    |> change(max_participants: max_participants)
    |> validate_limit()
  end

  @doc "A rating request decided by a platform admin: `rated` becomes yes or no."
  def rated_changeset(event, rated) when rated in ~w(yes no) do
    event
    |> change(rated: rated)
    |> validate_inclusion(:rated, @rated)
    |> check_constraint(:rated, name: :rated_known)
  end

  @doc "The head lets guests register or not; a rated event never takes them."
  def guests_changeset(event, guests?) when is_boolean(guests?) do
    event
    |> change(guests: guests?)
    |> no_guests_when_rated()
    |> check_constraint(:guests, name: :guests_not_rated)
  end

  @doc "Whether the event counts toward ratings or asks to (either way: no guests)."
  def rated?(%{rated: rated}), do: rated in ~w(requested yes)

  # a rated event (or one asking to be) takes signed-in people only
  defp no_guests_when_rated(changeset) do
    if get_field(changeset, :rated) in ~w(requested yes),
      do: put_change(changeset, :guests, false),
      else: changeset
  end

  # the field's value, changed or not: changeset/1 casts nothing
  defp validate_limit(changeset) do
    case get_field(changeset, :max_participants) do
      max when is_integer(max) and max < 1 ->
        add_error(changeset, :max_participants, "must be greater than %{number}",
          validation: :number,
          kind: :greater_than,
          number: 0
        )

      _none_or_positive ->
        changeset
    end
    |> check_constraint(:max_participants, name: :max_participants_positive)
  end

  defp put_uuid(changeset) do
    case get_field(changeset, :uuid) do
      nil -> put_change(changeset, :uuid, Ecto.UUID.generate())
      _ -> changeset
    end
  end
end
