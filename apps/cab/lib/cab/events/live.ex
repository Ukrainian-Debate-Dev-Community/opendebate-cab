defmodule Cab.Events.Live do
  @moduledoc """
  An event's live side: the engine state the pages read (`state/1`),
  its stage, and the broadcast that tells every open page to read
  again.
  """

  use Gettext, backend: CabWeb.Gettext

  alias Cab.Clubs
  alias Cab.EngineApi
  alias Cab.Events.{Event, Query, Support}

  @doc """
  Live updates: every write that changes what an event page shows
  announces it on the event's topic; live pages re-read the state.
  """
  def subscribe(%Event{uuid: uuid}), do: Phoenix.PubSub.subscribe(Cab.PubSub, Support.topic(uuid))

  @doc """
  Announces a change to everyone watching the event. The writer reads
  the engine state ONCE and pushes it, so a hundred open pages cost the
  engine one read instead of a hundred; pages fall back to reading it
  themselves only when that read failed.
  """
  def broadcast(%Event{uuid: uuid} = event) do
    if watched?(uuid) do
      # the first writer becomes the reader; writers arriving while it
      # reads only count themselves, and the reader reads once more for
      # all of them - twenty simultaneous ballots cost a read or two
      if :ets.update_counter(:cab_event_changes, uuid, 1, {uuid, 0}) == 1 do
        try do
          publish_until_settled(event, 1)
        rescue
          error ->
            # never leave the event stuck as "being read"
            :ets.insert(:cab_event_changes, {uuid, 0})
            reraise error, __STACKTRACE__
        end
      end
    else
      Phoenix.PubSub.broadcast(Cab.PubSub, Support.topic(uuid), {:event_changed, uuid})
    end

    :ok
  end

  defp publish_until_settled(%Event{uuid: uuid} = event, seen) do
    message =
      with %Event{} = fresh <- Query.get_by_uuid(uuid),
           {:ok, state} <- state(%{fresh | club: Support.event_club(event)}) do
        {:event_state, uuid, state}
      else
        _ -> {:event_changed, uuid}
      end

    Phoenix.PubSub.broadcast(Cab.PubSub, Support.topic(uuid), message)

    case :ets.update_counter(:cab_event_changes, uuid, -seen) do
      0 -> :ok
      pending -> publish_until_settled(event, pending)
    end
  end

  # nobody watching (API-only writes, tests) = no state read at all
  defp watched?(uuid), do: Registry.lookup(Cab.PubSub, Support.topic(uuid)) != []

  @doc """
  The event as the pages and the JSON API see it, composed from
  engine state plus the gateway's registration window:
  `%{engine_event, round, signups, rooms, stage}` where stage is `:signup`
  (no rooms, sign-ups open), `:closed` (no rooms, sign-ups closed),
  `:running` (rooms made) or `:done` (event completed). Reads run as
  the club head's node user.
  """
  def state(%Event{} = event) do
    club = Support.event_club(event)

    with {:ok, actor} <- Clubs.club_actor(club),
         [event_r, round_r, signups_r, rooms_r] <- state_reads(actor, event),
         {:ok, engine_event} <- event_r,
         {:ok, round} <- round_r,
         {:ok, signups} <- signups_r,
         {:ok, rooms} <- rooms_r do
      {:ok,
       %{
         engine_event: engine_event,
         round: round,
         signups: signups,
         rooms: rooms |> number_rooms() |> attach_preps(event),
         stage: stage(engine_event, rooms, event)
       }}
    end
  end

  # rooms carry their number inside the event ("no": 1, 2, ...) in
  # creation order; the engine id stays the room's address
  defp number_rooms(rooms) do
    rooms
    |> Enum.sort_by(& &1["id"])
    |> Enum.with_index(1)
    |> Enum.map(fn {room, no} -> Map.put(room, "no", no) end)
  end

  # each room's prep timer, when one runs: the engine keeps when prep
  # ends; the pages read it as "prep_until"
  defp attach_preps(rooms, _session) do
    Enum.map(rooms, fn
      %{"prep_ends_at" => ends_at} = room when is_binary(ends_at) ->
        Map.put(room, "prep_until", ends_at)

      room ->
        room
    end)
  end

  # the four engine reads are independent once the round id is known
  # (stamped at open) - fan them out instead of paying their sum
  defp state_reads(actor, %Event{engine_round_id: round_id} = event)
       when is_integer(round_id) do
    fan_out([
      fn -> EngineApi.get_event(actor, event.engine_event_id) end,
      fn -> round_by_sequence(actor, event.engine_event_id, 1) end,
      fn -> EngineApi.list_participants(actor, event.engine_event_id) end,
      fn -> EngineApi.list_rooms(actor, round_id) end
    ])
  end

  # legacy row without the stamp: the rooms read waits for the round
  defp state_reads(actor, %Event{} = event) do
    [event_r, round_r, signups_r] =
      fan_out([
        fn -> EngineApi.get_event(actor, event.engine_event_id) end,
        fn -> round_by_sequence(actor, event.engine_event_id, 1) end,
        fn -> EngineApi.list_participants(actor, event.engine_event_id) end
      ])

    rooms_r = with {:ok, round} <- round_r, do: EngineApi.list_rooms(actor, round["id"])
    [event_r, round_r, signups_r, rooms_r]
  end

  defp fan_out(funs) do
    funs
    |> Task.async_stream(& &1.(), timeout: 30_000, ordered: true)
    |> Enum.map(fn {:ok, result} -> result end)
  end

  defp stage(%{"status" => "completed"}, _rooms, _session), do: :done
  defp stage(_engine_event, [], %Event{signups_closed_at: nil}), do: :signup
  defp stage(_engine_event, [], %Event{}), do: :closed
  defp stage(_engine_event, _rooms, _session), do: :running

  @doc """
  The event's stage from cab's own records - for lists and
  overviews, no engine call. Detail pages use `state/1`, which reads
  the engine and is authoritative.
  """
  def stage_of(%Event{finished_at: %DateTime{}}), do: :done
  def stage_of(%Event{started_at: %DateTime{}}), do: :running
  def stage_of(%Event{signups_closed_at: %DateTime{}}), do: :closed
  def stage_of(%Event{}), do: :signup

  def round_by_sequence(actor, engine_event_id, sequence) do
    with {:ok, rounds} <- EngineApi.list_rounds(actor, engine_event_id) do
      case Enum.find(rounds, &(&1["sequence"] == sequence)) do
        nil -> {:error, dgettext("errors", "Something went wrong, try again.")}
        round -> {:ok, round}
      end
    end
  end
end
