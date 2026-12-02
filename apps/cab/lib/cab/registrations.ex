defmodule Cab.Registrations do
  @moduledoc """
  A signed-in person registers for an event on the club page with
  their answers to the club form: a member is asked the member fields
  (prefilled from their saved club answers), anyone else with an
  account the guest fields without the e-mail (cab has the account's
  address). The answers are kept for that event only - never
  written back to the member's saved answers - and only the head
  reads them (Responses). Guests register through `Cab.Links`
  (`register_guest/3` here). Both take a place under the event's
  participant limit (`Cab.Events.claim_place/2`).
  """

  import Ecto.Query

  alias Cab.{Clubs, Invitations, Links, Repo, Events}
  alias Cab.Accounts.User
  alias Cab.Registrations.Registration
  alias Cab.Events.Event

  @doc """
  The fields this person is asked, and the values to prefill:
  `{:member, fields, values}` or `{:account, fields, %{}}`.
  """
  def form_for(%Clubs.Club{} = club, %User{} = user) do
    case Clubs.membership_of(club, user) do
      %{status: "approved", answers: answers} ->
        {:member, Clubs.member_fields(club), Core.Forms.answer_values(answers)}

      _none ->
        {:account, account_fields(club), %{}}
    end
  end

  # the guest fields without the built-in e-mail
  defp account_fields(club),
    do: Enum.reject(Clubs.guest_fields(club), &(&1["id"] == "email"))

  @doc """
  Registers the signed-in user with their answers (`params` keyed by
  field id): checks them, signs up in the engine (or accepts a pending
  invitation, whose place is already taken), keeps the answers.
  `{:ok, participant_id}`, `{:error, {:answers, codes}}`, `{:error,
  :conflict, message}` when the event is full, or the engine's
  refusal.
  """
  def register(%User{} = user, %Event{} = event, params) do
    event = Repo.preload(event, :club)
    {_kind, fields, _values} = form_for(event.club, user)

    with {:ok, answers} <- check(fields, params),
         {:ok, participant_id} <- sign_up(user, event) do
      %Registration{
        event_id: event.id,
        user_id: user.id,
        engine_participant_id: participant_id,
        answers: answers
      }
      |> Repo.insert(
        on_conflict: {:replace, [:answers, :engine_participant_id, :updated_at]},
        conflict_target: [:event_id, :user_id]
      )

      {:ok, participant_id}
    end
  end

  @doc """
  A guest registers on the club page (`Cab.Links.register_guest/3`)
  while the event has a place; `{:error, :conflict, message}` when
  it is full.
  """
  def register_guest(%Event{} = event, name, answer_params) do
    Events.claim_place(event, fn -> Links.register_guest(event, name, answer_params) end)
  end

  defp check(fields, params) do
    case Core.Forms.validate_answers(fields, params, Clubs.answer_opts()) do
      {:ok, answers} -> {:ok, answers}
      {:error, codes} -> {:error, {:answers, codes}}
    end
  end

  defp sign_up(user, event) do
    case Invitations.pending(event, user) do
      nil ->
        with {:ok, participant} <-
               Events.claim_place(event, fn -> Events.signup(user, event) end),
             do: {:ok, participant["id"]}

      invitation ->
        with {:ok, :accepted} <- Invitations.accept(invitation, user),
             do: {:ok, invitation.engine_participant_id}
    end
  end

  @doc "The event's registrations with their users, oldest first."
  def for_event(%Event{} = event) do
    Repo.all(
      from r in Registration,
        where: r.event_id == ^event.id,
        order_by: r.inserted_at,
        preload: [:user]
    )
  end

  @doc "A removed signup's answers go with it."
  def forget_participant(%Event{} = event, participant_id) do
    Repo.delete_all(
      from r in Registration,
        where: r.event_id == ^event.id and r.engine_participant_id == ^participant_id
    )

    :ok
  end
end
