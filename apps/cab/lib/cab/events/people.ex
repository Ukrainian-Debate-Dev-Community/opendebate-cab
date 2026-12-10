defmodule Cab.Events.People do
  @moduledoc """
  Who takes part: sign-ups (members, accounts, guests), places and the
  limit, removal, check-in.
  """

  import Ecto.Query

  use Gettext, backend: CabWeb.Gettext

  alias Cab.Accounts
  alias Cab.Accounts.User
  alias Cab.Clubs
  alias Cab.EngineApi
  alias Cab.Repo
  alias Cab.Events.{Draw, Event, Live, Support}

  # the engine needs a role on every participant; signups enter as
  # speakers and Start re-roles whoever the head dragged into a chair
  @signup_role "speaker"
  # what a removed person's engine row keeps instead of their name
  @removed_name "removed"

  # cab's record of the engine's sign-up count moves with each add
  # (+1) or removal (-1) it makes; `claim_place/2` resets it from the
  # engine
  defp count_signups(result, %Event{id: id}, delta) when is_integer(id) do
    if result == :ok or match?({:ok, _}, result) do
      from(s in Event,
        where: s.id == ^id,
        update: [set: [signups_count: fragment("greatest(? + ?, 0)", s.signups_count, ^delta)]]
      )
      |> Repo.update_all([])
    end

    result
  end

  defp count_signups(result, _session, _delta), do: result

  @doc """
  A sign-up (`fun`, the engine sign-up) taken only while the event
  has a place: self-registration and the head adding people alike. The event row is locked (`SELECT ... FOR
  UPDATE`) and the engine's sign-ups counted under the lock, so two
  people racing for the last place go one after the other and the
  second finds it taken. Returns `fun`'s result, or `{:error,
  :conflict, message}` when the event is full.
  """
  def claim_place(%Event{} = event, fun) do
    club = Support.event_club(event)

    {:ok, result} =
      Repo.transaction(
        fn ->
          locked = Repo.one!(from s in Event, where: s.id == ^event.id, lock: "FOR UPDATE")

          with :ok <- require_place(%{locked | club: club}) do
            fun.()
          end
        end,
        timeout: :timer.seconds(60)
      )

    result
  end

  defp require_place(%Event{max_participants: nil}), do: :ok

  defp require_place(%Event{max_participants: max} = event) do
    with {:ok, state} <- Live.state(event) do
      # the count lists read follows the engine's
      Support.record(event, signups_count: length(state.signups))

      if length(state.signups) < max,
        do: :ok,
        else: {:error, :conflict, dgettext("errors", "Registration is full.")}
    end
  end

  @doc """
  Is the event full - a limit set and reached? From cab's record of
  the sign-ups, no engine call (`claim_place/2` counts the engine's).
  """
  def full?(%Event{max_participants: max, signups_count: count}),
    do: is_integer(max) and count >= max

  @doc "The places left under the event's limit, or nil without one."
  def places_left(%Event{max_participants: nil}), do: nil
  def places_left(%Event{max_participants: max, signups_count: count}), do: max(max - count, 0)

  @doc "Is this sign-up checked in (marked present by the head)?"
  def checked_in?(participant), do: participant["checked_in"] == true

  @doc """
  Who the draw is for: those checked in, once the head has checked
  anyone in; before that, everyone registered.
  """
  def present(signups) do
    case Enum.filter(signups, &checked_in?/1) do
      [] -> signups
      here -> here
    end
  end

  @doc """
  CHECK-IN: the head marks people present (or not) - one, the picked
  ones, or everyone - in the engine's own check-in, until the spar is
  finished. `:ok`, `{:error, :forbidden}` or the engine's refusal.
  """
  def check_in(%User{} = user, %Event{} = event, participant_ids, here?)
      when is_list(participant_ids) and is_boolean(here?) do
    club = Support.event_club(event)

    result =
      with true <- Clubs.covers?(Clubs.role_for(club, user), :owner) || {:error, :forbidden},
           true <-
             is_nil(event.finished_at) ||
               {:error, :conflict,
                dgettext("errors", "This event is finished, so its people stay on record.")},
           {:ok, actor} <- Clubs.club_actor(club),
           {:ok, _} <- mark_present(actor, event, participant_ids, here?) do
        :ok
      end

    Support.notify(result, event)
  end

  defp mark_present(_actor, _session, [], _here?), do: {:ok, :none}

  defp mark_present(actor, event, [id], here?),
    do: EngineApi.check_in(actor, event.engine_event_id, id, here?)

  defp mark_present(actor, event, ids, here?),
    do: EngineApi.check_in_many(actor, event.engine_event_id, ids, here?)

  @doc """
  Registration: the user registers themselves for this event - no
  role; the head decides who judges and who speaks at allocation.
  Only while the event is `:signup` (409 gate once sign-ups close).
  Their engine counterpart is ensured lazily; the engine enforces one
  registration per user per event.
  """
  def signup(%User{} = user, %Event{} = event) do
    display_name = Support.presence(user.name) || user.username

    result =
      with {:ok, state} <- Live.state(event),
           :ok <- Support.require_stage(state, :signup),
           {:ok, actor} <- Support.actor_for(user) do
        EngineApi.add_participant(
          actor,
          event.engine_event_id,
          display_name,
          @signup_role,
          actor
        )
      end

    result |> count_signups(event, 1) |> Support.notify(event)
  end

  @doc """
  The head seats a registered person who has not accepted yet: the
  engine participant carries their name but no user, and the engine
  returns a one-time claim token the person redeems when they accept
  (`Cab.Invitations`). Only while `:signup`. Returns the engine
  participant, `raw_claim_token` included.
  """
  def add_unclaimed(%User{} = head, %Event{} = event, display_name) do
    result =
      with {:ok, state} <- Live.state(event),
           :ok <- Support.require_stage(state, :signup),
           {:ok, head_actor} <- Support.owner_actor(head, Support.event_club(event)) do
        EngineApi.add_participant(
          head_actor,
          event.engine_event_id,
          display_name,
          @signup_role,
          nil
        )
      end

    result |> count_signups(event, 1) |> Support.notify(event)
  end

  @doc """
  A guest registers through the shared URL or is added by name: an
  engine participant with no engine account behind it, made as the
  club head. Only while `:signup`. Returns the engine participant,
  `raw_claim_token` included - the guest's link keeps both.
  """
  def add_guest(%Event{} = event, display_name) do
    club = Support.event_club(event)

    result =
      with {:ok, state} <- Live.state(%{event | club: club}),
           :ok <- Support.require_stage(state, :signup),
           {:ok, head_actor} <- Clubs.club_actor(club) do
        EngineApi.add_participant(
          head_actor,
          event.engine_event_id,
          display_name,
          @signup_role,
          nil
        )
      end

    result |> count_signups(event, 1) |> Support.notify(event)
  end

  @doc """
  An invited person declines: off the waitlist their place goes like
  any removal; seated, the place stays (its scores are the event's
  record) but their name is overwritten. Runs as the club head.
  """
  def release_unclaimed(%Event{} = event, participant_id) do
    club = Support.event_club(event)

    result =
      with {:ok, state} <- Live.state(%{event | club: club}),
           {:ok, _participant} <- Support.find_participant(state.signups, participant_id),
           {:ok, head_actor} <- Clubs.club_actor(club),
           {:ok, _} <-
             EngineApi.update_participant(head_actor, event.engine_event_id, participant_id, %{
               display_name: @removed_name
             }) do
        if MapSet.member?(Draw.seated_ids(state.rooms), participant_id) do
          :ok
        else
          with {:ok, _} <-
                 EngineApi.delete_participant(head_actor, event.engine_event_id, participant_id),
               do: count_signups(:ok, event, -1)
        end
      end

    Support.notify(result, event)
  end

  @doc """
  The head signs an approved member up on their behalf (full-control
  doctrine). The registration is made as the head (privileged engine
  callers may register other users) but carries the member's engine
  user id, so the signup is indistinguishable from a self-signup.
  """
  def signup_for(%User{} = head, %Event{} = event, username) do
    club = Support.event_club(event)

    result =
      with {:ok, state} <- Live.state(event),
           :ok <- Support.require_stage(state, :signup),
           {:ok, member} <- approved_member(club, username),
           {:ok, member_actor} <- Support.actor_for(member),
           {:ok, head_actor} <- Support.owner_actor(head, Support.event_club(event)) do
        display_name = Support.presence(member.name) || member.username

        EngineApi.add_participant(
          head_actor,
          event.engine_event_id,
          display_name,
          @signup_role,
          member_actor
        )
      end

    result |> count_signups(event, 1) |> Support.notify(event)
  end

  defp approved_member(club, username) do
    with %User{} = user <- Accounts.get_user_by_username(username),
         true <- Clubs.covers?(Clubs.role_for(club, user), :member) do
      {:ok, user}
    else
      _ ->
        {:error,
         dgettext("errors", "%{name} is not a member of this club.",
           name: username || dgettext("errors", "That person")
         )}
    end
  end

  @doc """
  REMOVE - the one verb for taking a person out of an event: the head
  removes anyone, a person removes themselves. Only people on the
  waitlist go: everyone before rooms exist, afterwards whoever is not
  seated in a room (a seated person's scores are the event's
  record). Removal keeps no personal data: the engine row's name is
  overwritten before the engine archives it, and a guest's cab
  account and personal link are deleted. The engine calls run as the
  club head after the gateway authorises.
  """
  def remove_signup(%User{} = user, %Event{} = event, participant_id)
      when is_integer(participant_id) do
    club = Support.event_club(event)

    result =
      with {:ok, state} <- Live.state(%{event | club: club}),
           {:ok, participant} <- Support.find_participant(state.signups, participant_id),
           :ok <- authorize_remove(participant, user, club),
           :ok <- require_waitlisted(state, participant),
           {:ok, head_actor} <- Clubs.club_actor(club),
           {:ok, _} <-
             EngineApi.update_participant(head_actor, event.engine_event_id, participant_id, %{
               display_name: @removed_name
             }),
           {:ok, _} <-
             EngineApi.delete_participant(head_actor, event.engine_event_id, participant_id) do
        Cab.Links.purge_guest(participant["id"])
        Cab.Invitations.forget_participant(event, participant_id)
        Cab.Registrations.forget_participant(event, participant_id)
        :ok
      end

    result |> count_signups(event, -1) |> Support.notify(event)
  end

  @doc """
  Several removals at once: each id goes through `remove_signup/3`, so
  the rules are the single removal's. Everyone who can go goes; the
  rest come back with the reason they stay, in the order asked.
  """
  def remove_signups(%User{} = user, %Event{} = event, participant_ids)
      when is_list(participant_ids) do
    participant_ids
    |> Enum.uniq()
    |> Enum.reduce(%{removed: [], refused: []}, fn participant_id, acc ->
      case remove_signup(user, event, participant_id) do
        :ok -> %{acc | removed: [participant_id | acc.removed]}
        error -> %{acc | refused: [{participant_id, refusal(error)} | acc.refused]}
      end
    end)
    |> then(&%{removed: Enum.reverse(&1.removed), refused: Enum.reverse(&1.refused)})
  end

  defp refusal({:error, :conflict, message}) when is_binary(message), do: message
  defp refusal({:error, message}) when is_binary(message), do: message

  defp refusal({:error, :forbidden}),
    do: dgettext("errors", "Only the club head can remove other people.")

  defp refusal({:error, %{} = details}) when not is_struct(details),
    do: details |> Map.values() |> Enum.join(" ")

  defp refusal(_other), do: dgettext("errors", "Something went wrong, try again.")

  defp require_waitlisted(%{stage: :done}, _participant),
    do:
      {:error, :conflict,
       dgettext("errors", "This event is finished, so its people stay on record.")}

  defp require_waitlisted(%{rooms: rooms}, participant) do
    if MapSet.member?(Draw.seated_ids(rooms), participant["id"]),
      do:
        {:error, :conflict,
         dgettext(
           "errors",
           "%{name} is seated in a room. Only people still waiting can be removed.",
           name: participant["display_name"]
         )},
      else: :ok
  end

  defp authorize_remove(participant, %User{} = user, club) do
    cond do
      Clubs.covers?(Clubs.role_for(club, user), :owner) -> :ok
      own_participant?(participant, user) -> :ok
      true -> {:error, :forbidden}
    end
  end

  @doc """
  Is this engine participant the user's own? A signed-in person by
  their engine account; a guest by the participant their personal
  link holds (a guest has no engine account).
  """
  def own_participant?(participant, %User{node_user_id: node_user_id} = user) do
    (is_integer(node_user_id) and participant["user_id"] == node_user_id) or
      participant["id"] in Cab.Links.participant_ids(user.id)
  end
end
