defmodule CabWeb.MemberHTML do
  @moduledoc "The member roster and the shared Club Events table."
  use CabWeb, :html

  embed_templates "member_html/*"

  @doc """
  The Club Events table - every event: name, date and time,
  status in words ("registration full" once an open event's limit
  is reached), and the viewer's action (Register / Cancel
  registration while it takes sign-ups, else Open); shared by the
  club and owner pages.
  """
  attr :club, :any, required: true
  attr :archive, :list, required: true

  attr :mine, :map,
    default: %{},
    doc: "event uuid => the viewer's participant id (open events)"

  attr :owner, :boolean,
    default: false,
    doc: "the head's edit view: every row opens the owner tree"

  attr :id, :string, default: "club-events"
  attr :title, :string, default: nil, doc: "Club Spars by default"
  attr :empty, :string, default: nil
  attr :more, :string, default: nil, doc: "a link to the whole list (the Spars page)"

  attr :groups, :list,
    default: [],
    doc: "{group, label} pills switching the rows (each row's `:group`)"

  attr :show, :string, default: nil, doc: "the group shown first"

  def archive_section(assigns)

  # a membership role in words
  defp role_word("head"), do: gettext("head")
  defp role_word("member"), do: gettext("member")
  defp role_word(role), do: role
end
