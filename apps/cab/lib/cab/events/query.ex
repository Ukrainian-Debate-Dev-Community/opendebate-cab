defmodule Cab.Events.Query do
  @moduledoc """
  Finding events in cab's own rows - by uuid, per club, the current
  and next one, the club's list and archive, counts - without calling
  the engine.
  """

  import Ecto.Query

  use Gettext, backend: CabWeb.Gettext

  alias Cab.Accounts.User
  alias Cab.Clubs.{Club, Membership}
  alias Cab.Repo
  alias Cab.Events.{Event, Live, People}
  alias Cab.Invitations.Invitation
  alias Cab.Links.Link
  alias Cab.Registrations.Registration

  @statuses ~w(upcoming open full closed running finished)
  @limit 50
  @limit_max 200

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
  The club page's "Club events" table: EVERY event, latest first,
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
        status: status(event),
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

  @doc """
  Events across clubs as `viewer` may see them (anonymous: nil) - a
  public club's events, and a private club's for its members (an admin
  sees all) - latest date first, each with its club and `status`.
  Filters, all optional: `rated` (yes: rated by an admin; no: not, a
  request still pending included), `guests` (yes | no: whether guests
  may register), `club` (a club
  uuid), `q` (words in the event's or the club's name), `format` (a
  `Cab.Format` key: bp | aus), `status` (upcoming - not started -, or open | full | closed | running | finished, as
  `stage_of/1` and `full?/1` read the row), `mine` (true: events the
  viewer attends - registered, invited, on a personal link - or runs,
  as an approved head of the club), `limit` (1-#{@limit_max}, default
  #{@limit}). Reads cab's rows only, never the engine. `{:error,
  message}` for a filter it does not know.
  """
  def list(viewer, filters \\ %{}) do
    with {:ok, query} <- filter(visible(viewer), Map.new(filters), viewer) do
      events =
        query
        |> order_by([e], desc: coalesce(e.scheduled_at, e.inserted_at), desc: e.id)
        |> limit(^limit(filters))
        |> preload(:club)
        |> Repo.all()

      {:ok, Enum.map(events, &Map.put(&1, :status, status(&1)))}
    end
  end

  @doc "An event's status as lists show it: open | full | closed | running | finished."
  def status(%Event{} = event) do
    case Live.stage_of(event) do
      :signup -> if People.full?(event), do: :full, else: :open
      :closed -> :closed
      :running -> :running
      :done -> :finished
    end
  end

  defp visible(%User{is_admin: true}),
    do:
      from(e in Event,
        as: :event,
        join: c in assoc(e, :club),
        as: :club,
        where: is_nil(c.archived_at)
      )

  defp visible(viewer) do
    member_of = member_club_ids(viewer)

    from e in Event,
      as: :event,
      join: c in assoc(e, :club),
      as: :club,
      where: is_nil(c.archived_at) and (not c.is_private or c.id in ^member_of)
  end

  defp member_club_ids(%User{id: id}),
    do:
      Repo.all(
        from m in Membership,
          where: m.user_id == ^id and m.status == "approved",
          select: m.club_id
      )

  defp member_club_ids(_viewer), do: []

  defp filter(query, filters, viewer) do
    Enum.reduce_while(filters, {:ok, query}, fn {key, value}, {:ok, query} ->
      case narrow(query, to_string(key), value, viewer) do
        {:ok, query} -> {:cont, {:ok, query}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp narrow(query, _key, value, _viewer) when value in [nil, ""], do: {:ok, query}

  defp narrow(query, "rated", "yes", _viewer),
    do: {:ok, where(query, [event: e], e.rated == "yes")}

  defp narrow(query, "rated", "no", _viewer),
    do: {:ok, where(query, [event: e], e.rated != "yes")}

  defp narrow(_query, "rated", _rated, _viewer),
    do: {:error, dgettext("errors", "rated is yes or no.")}

  defp narrow(query, "guests", yes_no, _viewer) when yes_no in ["yes", "no"],
    do: {:ok, where(query, [event: e], e.guests == ^(yes_no == "yes"))}

  defp narrow(_query, "guests", _guests, _viewer),
    do: {:error, dgettext("errors", "guests is yes or no.")}

  defp narrow(query, "q", text, _viewer) when is_binary(text) do
    pattern = Core.Text.contains(text)
    {:ok, where(query, [event: e, club: c], ilike(e.name, ^pattern) or ilike(c.name, ^pattern))}
  end

  defp narrow(query, "format", format, _viewer) do
    if format in Cab.Format.keys(),
      do: {:ok, where(query, [event: e], e.format == ^format)},
      else: {:error, dgettext("errors", "Unknown format.")}
  end

  defp narrow(query, "club", uuid, _viewer) do
    case Ecto.UUID.cast(uuid) do
      {:ok, uuid} -> {:ok, where(query, [club: c], c.uuid == ^uuid)}
      :error -> {:error, dgettext("errors", "Unknown club.")}
    end
  end

  defp narrow(query, "status", status, _viewer) when status in @statuses,
    do: {:ok, where_status(query, status)}

  defp narrow(_query, "status", _status, _viewer),
    do:
      {:error,
       dgettext("errors", "Unknown status: upcoming, open, full, closed, running or finished.")}

  defp narrow(query, "mine", mine, viewer) when mine in [true, "true"] do
    case viewer do
      %User{id: id} ->
        {:ok,
         where(
           query,
           [event: e, club: c],
           e.id in subquery(attending(id)) or c.id in subquery(heading(id))
         )}

      _anonymous ->
        {:ok, where(query, false)}
    end
  end

  defp narrow(query, "mine", mine, _viewer) when mine in [false, "false"], do: {:ok, query}

  defp narrow(_query, "mine", _mine, _viewer),
    do: {:error, dgettext("errors", "mine is true or false.")}

  defp narrow(query, "limit", _limit, _viewer), do: {:ok, query}

  defp narrow(_query, key, _value, _viewer),
    do: {:error, dgettext("errors", "Unknown filter: %{key}.", key: key)}

  # the same reading as status/1, in SQL, so limit counts the right rows
  # not started yet: registration open, full or closed
  defp where_status(query, "upcoming"),
    do: where(query, [event: e], is_nil(e.started_at) and is_nil(e.finished_at))

  defp where_status(query, "finished"), do: where(query, [event: e], not is_nil(e.finished_at))

  defp where_status(query, "running"),
    do: where(query, [event: e], not is_nil(e.started_at) and is_nil(e.finished_at))

  defp where_status(query, "closed"),
    do:
      where(
        query,
        [event: e],
        not is_nil(e.signups_closed_at) and is_nil(e.started_at) and is_nil(e.finished_at)
      )

  defp where_status(query, open_or_full) do
    signup =
      where(
        query,
        [event: e],
        is_nil(e.signups_closed_at) and is_nil(e.started_at) and is_nil(e.finished_at)
      )

    if open_or_full == "full",
      do:
        where(
          signup,
          [event: e],
          not is_nil(e.max_participants) and e.signups_count >= e.max_participants
        ),
      else:
        where(
          signup,
          [event: e],
          is_nil(e.max_participants) or e.signups_count < e.max_participants
        )
  end

  defp attending(user_id) do
    registered = from r in Registration, where: r.user_id == ^user_id, select: r.event_id
    invited = from i in Invitation, where: i.user_id == ^user_id, select: i.event_id

    linked =
      from l in Link,
        where: l.user_id == ^user_id and is_nil(l.revoked_at) and not is_nil(l.event_id),
        select: l.event_id

    registered |> union(^invited) |> union(^linked)
  end

  defp heading(user_id),
    do:
      from(m in Membership,
        where: m.user_id == ^user_id and m.role == "head" and m.status == "approved",
        select: m.club_id
      )

  defp limit(filters) do
    case Integer.parse(to_string(filters[:limit] || filters["limit"] || "")) do
      {n, ""} when n >= 1 -> min(n, @limit_max)
      _ -> @limit
    end
  end
end
