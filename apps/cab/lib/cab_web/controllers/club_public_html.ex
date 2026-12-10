defmodule CabWeb.ClubPublicHTML do
  @moduledoc """
  The club's public pages: the club page (profile + Club Events), the
  club standings (teams, speakers, judges) and the join-request form.
  """
  use CabWeb, :html

  import Ui.FormComponents,
    only: [
      answer_name: 1,
      block_type: 1,
      field_label: 1,
      input_type: 1,
      placeholder: 1,
      prompt: 1
    ]

  embed_templates "club_public_html/*"

  # list_members/1 orders head first
  defp head_name([%{user: user} | _rest]), do: person_name(user)
  defp head_name([]), do: nil

  # the section's own form is the page's gold action while it is open
  defp form_open?(%{kind: kind, done: nil}) when kind in [:guest, :member, :account], do: true
  defp form_open?(_registration), do: false

  # the event line shows above a form (and a running event)
  defp header?(%{done: %{}}), do: false
  defp header?(%{kind: kind}), do: kind in [:guest, :member, :account, :full, :running]

  # the places left under the event's limit, while it takes sign-ups
  defp places_left(%{kind: kind, event: event}) when kind in [:guest, :member, :account],
    do: Cab.Events.places_left(event)

  defp places_left(_registration), do: nil

  # the Register button's menu: the other events taking sign-ups the
  # viewer is not registered for,
  # each opening this section for itself
  defp event_menu(club, %{choices: choices, event: event}) do
    for %{event: other, registered: false} <- choices, other.id != event.id do
      %{
        label: event_title(other),
        href: ~p"/c/#{club.uuid}?#{[event: other.uuid]}" <> "#register",
        at: other.scheduled_at
      }
    end
  end

  defp event_title(event), do: event.name || gettext("The next event")

  @doc "The club page's lead line: city, formats and when it meets."
  def club_lead(club) do
    [club.city, CabWeb.ClubProfile.formats(club.formats, club.format_other), club.meeting_info]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(". ")
    |> then(&if(&1 == "", do: nil, else: &1))
  end

  @doc "Whether the About card has anything the page does not show already."
  def about?(club, members) do
    Enum.any?([
      club.description,
      head_name(members),
      club.contacts,
      CabWeb.ClubProfile.languages(club.languages, club.language_other),
      CabWeb.ClubProfile.audiences(club.audiences)
    ])
  end

  @doc "The soonest event still taking or closing sign-ups (the club's next one), nil without one."
  def next_event(rows) do
    rows
    |> Enum.filter(&(&1.status in [:open, :full, :closed]))
    |> Enum.min_by(& &1.date, DateTime, fn -> nil end)
  end

  # the club page's one table: coming (not finished, running first,
  # then the soonest) and past (the latest five), each row's group
  defp club_rows(rows) do
    coming =
      rows
      |> Enum.reject(&(&1.status == :finished))
      |> Enum.sort_by(&{&1.status != :running, DateTime.to_unix(&1.date)})

    past = rows |> Enum.filter(&(&1.status == :finished)) |> Enum.take(5)

    Enum.map(coming, &Map.put(&1, :group, "coming")) ++
      Enum.map(past, &Map.put(&1, :group, "past"))
  end

  # the pills, only when there is both something coming and something past
  defp club_groups(rows) do
    if Enum.any?(rows, &(&1.group == "coming")) and Enum.any?(rows, &(&1.group == "past")),
      do: [{"coming", gettext("Coming up")}, {"past", gettext("Past")}],
      else: []
  end

  defp first_group(rows),
    do: if(Enum.any?(rows, &(&1.group == "coming")), do: "coming", else: "past")

  # what cab keeps about a person who registers, and why - the "?"
  # beside Registration
  defp data_note(assigns) do
    ~H"""
    <p>{gettext("cab keeps only what running the event needs:")}</p>
    <ul>
      <li>
        {gettext(
          "your name and e-mail - from your Google or GitHub sign-in, or as you type them as a guest;"
        )}
      </li>
      <li>
        {gettext("your answers to the club's questions, which only the club's head sees;")}
      </li>
      <li>{gettext("your part in the event: your seat, ballots, results and feedback.")}</li>
    </ul>
    <p>
      {gettext(
        "We use it to put you in the draw and the results and to keep your events together under one name - nothing else. No advertising, no tracking, no profiling; nothing is sold or shared."
      )}
    </p>
    <p>
      {gettext(
        "A guest's e-mail only carries their personal link. The guest form is checked by Cloudflare Turnstile so that bots stay out."
      )}
      <.link href={~p"/policy"}>{gettext("Policy")}</.link>
    </p>
    """
  end

  @doc """
  The club page's registration section (#register) for the chosen
  event (with several taking sign-ups, Register's menu switches to
  another): a form while it takes sign-ups (the guest form,
  or the member's / account's fields as themselves), the guest's
  personal link once registered, else where things stand. With a
  participant limit the places left show above the form, and a full
  event says so instead of the form.
  """
  attr :club, :map, required: true
  attr :registration, :map, required: true

  def registration_section(assigns) do
    ~H"""
    <div id="register">
      <.section title={gettext("Registration")}>
        <:help>
          <.help id="register-data" label={gettext("What we keep about you, and why")}>
            <.data_note />
          </.help>
        </:help>
        <div :if={@registration.notice && !@registration.done} class="pad">
          <.banner kind={:good}>
            {gettext("You are registered for")}
            <b>{event_title(@registration.notice)}</b><span :if={@registration.notice.scheduled_at}>, <.local_time at={@registration.notice.scheduled_at} as={:short} /></span>.
          </.banner>
        </div>
        <div :if={header?(@registration)} class="pad scope-card">
          <p>
            <b>{event_title(@registration.event)}</b><span :if={@registration.event.scheduled_at}>,
            <.local_time
              at={@registration.event.scheduled_at}
              as={:short}
            /></span>
          </p>
          <p :if={places_left(@registration)}>
            {ngettext("%{count} place left", "%{count} places left", places_left(@registration))}
          </p>
        </div>
        <%= case {@registration.kind, @registration.done} do %>
          <% {_kind, %{} = done} -> %>
            <div class="pad">
              <.banner kind={:good}>
                {gettext("You are registered as %{name}.", name: done.link.user.name)}
              </.banner>
              <.copy_banner id="personal-link" url={done.personal_url}>
                {gettext("Personal link")}
              </.copy_banner>
              <p :if={match?({:sent, _}, done.mail)}>
                {gettext("We also sent it to %{email}.", email: elem(done.mail, 1))}
              </p>
              <p :if={match?({:failed, _}, done.mail)}>
                {gettext("We could not send it to %{email}. Copy it now.",
                  email: elem(done.mail, 1)
                )}
              </p>
              <p>
                {gettext(
                  "Keep this link — it IS your access: anyone with it acts as you. It opens your page for this event: your registration, your seat and the motion, the ballot if you adjudicate, and feedback."
                )}
              </p>
              <p>
                <.link href={~p"/l/#{done.link.code}"}>{gettext("Open your page for this event")}</.link>
              </p>
            </div>
          <% {:signin, nil} -> %>
            <%!-- the event takes no guests: no guest option --%>
            <div class="pad register-choice" id="register-signin">
              <.link
                class="btn-go"
                id="register-signin-button"
                href={
                  ~p"/signin?#{[return_to: "/c/#{@club.uuid}?event=#{@registration.event.uuid}#register"]}"
                }
              >
                {gettext("Sign in and register")}
              </.link>
              <p class="mut">
                {Cab.Links.no_guests_message(@registration.event)}
              </p>
            </div>
          <% {:guest, nil} -> %>
            <%!-- signing in is the way in; one line below offers the spar as a
                 guest, its form opening from the highlighted words (open again
                 when it comes back refused) --%>
            <div class="pad register-choice" id="register-signin">
              <.link
                class="btn-go"
                id="register-signin-button"
                href={
                  ~p"/signin?#{[return_to: "/c/#{@club.uuid}?event=#{@registration.event.uuid}#register"]}"
                }
              >
                {gettext("Sign in and register")}
              </.link>
            </div>
            <details
              class="guest-option"
              id="register-guest"
              open={@registration.errors != %{} or @registration.name not in [nil, ""]}
            >
              <summary>
                {gettext("Or debate in this event")}
                <mark>{gettext("as a guest")}</mark>
                {gettext("- your stats and rating won't be recorded.")}
              </summary>
              <CabWeb.RegistrationHTML.guest_form
                remember={"club:" <> @club.uuid}
                action={~p"/c/#{@club.uuid}/register"}
                hidden={[{"event", @registration.event.uuid}]}
                title={gettext("Register for %{event}", event: event_title(@registration.event))}
                fields={@registration.fields}
                logo={CabWeb.ClubProfile.logo_path(@club)}
                menu={event_menu(@club, @registration)}
                name={@registration.name}
                answers={@registration.values}
                errors={@registration.errors}
              />
            </details>
          <% {kind, _done} when kind in [:member, :account] -> %>
            <.form_for
              id="register-form"
              remember={"club:" <> @club.uuid}
              action={~p"/c/#{@club.uuid}/register"}
              hidden={[{"event", @registration.event.uuid}]}
              title={gettext("Register for %{event}", event: event_title(@registration.event))}
              logo={CabWeb.ClubProfile.logo_path(@club)}
              description={
                if kind == :member,
                  do:
                    gettext(
                      "Your saved answers are filled in. Changes here are for this event only; your defaults change on My page."
                    ),
                  else: gettext("You register with your account; one registration per event.")
              }
              errors={@registration.errors}
            >
              <:block
                :for={field <- @registration.fields}
                name={answer_name(field)}
                type={block_type(field)}
                label={field_label(field)}
                required={field["required"]}
                hint={field["hint"]}
                options={field["options"]}
                value={@registration.values[field["id"]]}
                input={input_type(field)}
                placeholder={placeholder(field)}
                prompt={prompt(field)}
                maxlength={Core.Forms.max_length(field)}
              />
              <:submit
                menu={event_menu(@club, @registration)}
                note={
                  gettext(
                    "You appear in this event's list right away; the club head seats you as a speaker or the adjudicator."
                  )
                }
              >
                {gettext("Register")}
              </:submit>
            </.form_for>
          <% {:full, _done} -> %>
            <div class="pad">
              {gettext("Registration is full.")}
              {gettext("Ask the club head about the next event.")}
            </div>
          <% {:registered, _done} -> %>
            <div class="pad">
              <p>
                {gettext("You are registered for this event.")}
                {gettext("Cancel or open it in Club events below.")}
              </p>
            </div>
          <% {:all_registered, _done} -> %>
            <div class="pad">
              <p>{gettext("You are registered for every event open for registration:")}</p>
              <p :for={choice <- @registration.choices}>
                <b>{event_title(choice.event)}</b><span :if={choice.event.scheduled_at}>,
                <.local_time
                  at={choice.event.scheduled_at}
                  as={:short}
                /></span>
              </p>
              <p>{gettext("Cancel or open them in Club events below.")}</p>
            </div>
          <% {:closed, _done} -> %>
            <div class="pad">
              {gettext("No events are open for registration right now.")}
              {gettext("Ask the club head about the next event.")}
            </div>
          <% {:running, _done} -> %>
            <div class="pad">
              {gettext("The event is running.")}
              <.link href={event_path(@registration.event.uuid)}>
                {gettext("watch rooms")}
              </.link>
              <p>{gettext("No events are open for registration right now.")}</p>
            </div>
          <% _other -> %>
        <% end %>
      </.section>
    </div>
    """
  end
end
