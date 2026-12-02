defmodule Cab.Events.Query do
  @moduledoc """
  Finding events in cab's own rows - by uuid, per club, the current
  and next one, the club's list and archive, counts - without calling
  the engine.
  """

  import Ecto.Query

  alias Cab.Clubs.Club
  alias Cab.Repo
  alias Cab.Events.{Event, Live, People}

  @doc "The event's short link, e.g. https://cab.example.org/k7m2q9 (room n appended)."
  def short_url(%Event{} = event, room_no \\ nil),
    do: Cab.ShortLinks.short_url(event, room_no)

  def get_by_uuid(uuid) do
    case Ecto.UUID.cast(uuid) do
      {:ok, uuid} -> Repo.one(from s in Event, where: s.uuid == ^uuid, preload: :club)
      :error -> nil
    end
  end

  @doc "The club's events, latest date first (scheduled, else opened)."
  def list_for_club(%Club{} = club) do
    Repo.all(
      from s in Event,
        where: s.club_id == ^club.id,
        order_by: [desc: coalesce(s.scheduled_at, s.inserted_at), desc: s.id]
    )
  end

  @doc """
  The club's events taking sign-ups (not closed, started or
  finished), nearest scheduled date first (unscheduled last, newest
  first) - the club page's registration section offers each.
  """
  def open_for_club(%Club{} = club) do
    Repo.all(
      from s in Event,
        where:
          s.club_id == ^club.id and is_nil(s.finished_at) and is_nil(s.started_at) and
            is_nil(s.signups_closed_at),
        order_by: [asc_nulls_last: s.scheduled_at, desc: s.id]
    )
  end

  @doc """
  The club's event people are looking for: a running one, else the
  unfinished one with the nearest scheduled date (unscheduled last),
  else the one finished last; nil for a club with no events.
  """
  def focus_for_club(%Club{} = club), do: current_for_club(club) || last_finished(club)

  defp last_finished(club) do
    Repo.one(
      from s in Event,
        where: s.club_id == ^club.id and not is_nil(s.finished_at),
        order_by: [desc: s.finished_at, desc: s.id],
        limit: 1
    )
  end

  @doc "The club's event with this uuid, or nil - guards cross-club ids."
  def get_for_club(%Club{} = club, uuid) do
    case get_by_uuid(uuid) do
      %Event{club_id: club_id} = event when club_id == club.id -> event
      _ -> nil
    end
  end

  @doc "Rooms made per club, as `%{club_id => count}` (cab's records)."
  def room_counts(club_ids) do
    Repo.all(
      from s in Event,
        where: s.club_id in ^club_ids,
        group_by: s.club_id,
        select: {s.club_id, sum(s.rooms_count)}
    )
    |> Map.new()
  end

  @doc "Event counts for the given club ids, as `%{club_id => count}` (front-page directory)."
  def event_counts(club_ids) do
    Repo.all(
      from s in Event,
        where: s.club_id in ^club_ids,
        group_by: s.club_id,
        select: {s.club_id, count(s.id)}
    )
    |> Map.new()
  end

  @doc """
  The club's unfinished event, or nil: a running one first, else the
  nearest scheduled date (unscheduled last, newest first).
  """
  def current_for_club(%Club{} = club) do
    Repo.one(
      from s in Event,
        where: s.club_id == ^club.id and is_nil(s.finished_at),
        order_by: [
          asc: is_nil(s.started_at),
          asc_nulls_last: s.scheduled_at,
          desc: s.id
        ],
        limit: 1
    )
  end

  @doc """
  Each club's unfinished event and its stage, as
  %{club_id => {event, stage, rooms}} - cab's own records, no engine
  call; a club with no unfinished event maps to nil.
  """
  def next_by_club(clubs) do
    for club <- clubs, into: %{} do
      case current_for_club(club) do
        %Event{} = event -> {club.id, {event, Live.stage_of(event), event.rooms_count}}
        nil -> {club.id, nil}
      end
    end
  end

  @doc """
  The club page's "Club Spars" table: EVERY event, latest first,
  with its status from cab's records - open (registration open) |
  full (open, the limit reached) | closed | running | finished. Pure
  database, no engine call.
  """
  def club_events(%Club{} = club) do
    for event <- list_for_club(club) do
      %{
        event_uuid: event.uuid,
        name: event.name,
        date: event.scheduled_at || event.inserted_at,
        status:
          case Live.stage_of(event) do
            :signup -> if People.full?(event), do: :full, else: :open
            :closed -> :closed
            :running -> :running
            :done -> :finished
          end,
        winner: event.winner_name
      }
    end
  end

  @doc """
  The FINISHED events (the standings selector), newest finish
  first, from cab's records - the winner is the engine's, copied
  verbatim at finish (rule 0).
  """
  def archive(%Club{} = club) do
    Repo.all(
      from s in Event,
        where: s.club_id == ^club.id and not is_nil(s.finished_at),
        order_by: [desc: coalesce(s.scheduled_at, s.inserted_at), desc: s.id]
    )
    |> Enum.map(fn event ->
      %{
        event_uuid: event.uuid,
        name: event.name,
        date: event.scheduled_at || event.inserted_at,
        winner: event.winner_name
      }
    end)
  end
end
