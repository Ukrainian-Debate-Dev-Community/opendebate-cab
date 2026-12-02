defmodule Cab.Events.Seats do
  @moduledoc """
  One person across events: their history, schedule and seats in
  running events.
  """

  import Ecto.Query

  alias Cab.Accounts.User
  alias Cab.EngineApi
  alias Cab.Repo
  alias Cab.Events.{Event, Live, People, Rooms, Support}

  @doc """
  The user's past participations, newest first - ONE engine call
  (`GET /users/history`, self-scoped) mapped onto cab's event rows:
  `%{date, club, club_uuid, event_uuid, role, won}`. `won` reads the
  winner recorded at finish; judges never "win". Events cab does
  not know (foreign events) are dropped.
  """
  def user_history(%User{node_user_id: node_user_id} = user) when is_integer(node_user_id) do
    with {:ok, actor} <- Support.actor_for(user),
         {:ok, data} <- EngineApi.user_history(actor) do
      by_engine_event =
        Enum.flat_map([{"adjudicator", "as_adjudicator"}, {"speaker", "as_player"}], fn {role,
                                                                                         key} ->
          for engine_event <- data[key] || [], do: {engine_event["id"], role}
        end)

      events =
        Repo.all(
          from s in Event,
            where: s.engine_event_id in ^Enum.map(by_engine_event, &elem(&1, 0)),
            preload: :club
        )
        |> Map.new(&{&1.engine_event_id, &1})

      for {engine_event_id, role} <- by_engine_event,
          event = events[engine_event_id],
          event != nil do
        %{
          date: event.finished_at || event.inserted_at,
          club: event.club.name,
          club_uuid: event.club.uuid,
          event_uuid: event.uuid,
          role: role,
          won: role == "speaker" and node_user_id in event.winner_user_ids
        }
      end
      |> Enum.sort_by(& &1.date, {:desc, DateTime})
    else
      _ -> []
    end
  end

  def user_history(%User{}), do: []

  @doc """
  The user's upcoming signups ACROSS CLUBS (the cabinet's schedule):
  the engine's self-scoped schedule read mapped back onto gateway
  events - `%{event, club, role}` rows, soonest first. Events
  the gateway does not know (foreign events) are dropped. A guest's
  are the events of their live personal links.
  """
  def user_schedule(%User{node_user_id: node_user_id} = user) when is_integer(node_user_id) do
    with {:ok, actor} <- Support.actor_for(user),
         {:ok, data} <- EngineApi.user_schedule(actor) do
      by_role =
        Enum.flat_map([{"adjudicator", "as_adjudicator"}, {"speaker", "as_player"}], fn {role,
                                                                                         key} ->
          for engine_event <- data[key] || [], do: {engine_event["id"], role}
        end)

      events =
        Repo.all(
          from s in Event,
            where: s.engine_event_id in ^Enum.map(by_role, &elem(&1, 0)),
            preload: :club
        )

      by_engine_event = Map.new(events, &{&1.engine_event_id, &1})

      for {engine_event_id, role} <- by_role,
          event = by_engine_event[engine_event_id],
          event != nil do
        %{event: event, club: event.club, role: role}
      end
      |> Enum.sort_by(&(&1.event.scheduled_at || &1.event.inserted_at), DateTime)
    else
      _ -> []
    end
  end

  # a guest has no engine account: their events are their live links
  def user_schedule(%User{} = user) do
    for link <- Cab.Links.active_for_user(user), link.event != nil do
      %{event: link.event, club: link.event.club, role: "guest"}
    end
    |> Enum.sort_by(&(&1.event.scheduled_at || &1.event.inserted_at), DateTime)
  end

  @doc """
  Where the user sits now: every running event (started, not
  finished) they are in, its rooms read once - one
  `%{event, club, state, room, role, room_team, participant_ids}`
  per seat, `role` `:chair` (they adjudicate the room) or `:speaker`
  (in `room_team`), `participant_ids` the user's engine places in the
  event. The rooms read names speakers without their accounts, so
  the user's places come from the sign-ups. My page's Now.
  """
  def user_seats(%User{} = user) do
    for %{event: event, club: club} <- Enum.uniq_by(user_schedule(user), & &1.event.id),
        event.started_at != nil and is_nil(event.finished_at),
        event = %{event | club: club},
        {:ok, state} <- [Live.state(event)],
        mine = for(p <- state.signups, People.own_participant?(p, user), do: p["id"]),
        room <- state.rooms,
        seat = seat_in(room, user, mine),
        seat != nil do
      Map.merge(
        %{event: event, club: club, state: state, room: room, participant_ids: mine},
        seat
      )
    end
  end

  defp seat_in(room, user, mine) do
    team =
      Enum.find(room["RoomTeams"] || [], fn room_team ->
        Enum.any?(
          room_team["RoomSpeakers"] || [],
          &(get_in(&1, ["EventParticipant", "id"]) in mine)
        )
      end)

    cond do
      Rooms.room_chair?(room, user) -> %{role: :chair, room_team: nil}
      team -> %{role: :speaker, room_team: team}
      true -> nil
    end
  end
end
