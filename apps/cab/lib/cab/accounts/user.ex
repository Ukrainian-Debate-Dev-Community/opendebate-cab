defmodule Cab.Accounts.User do
  use Ecto.Schema
  import Ecto.Changeset

  schema "users" do
    field :username, :string
    field :name, :string
    # the name in English (Latin letters), optional: English pages show it
    field :name_en, :string
    field :email, :string
    # when the person confirmed how their name shows (cab asks once)
    field :name_confirmed_at, :utc_datetime
    field :is_admin, :boolean, default: false
    field :node_user_id, :integer
    field :time_zone, :string
    # set per request: a personal-link identity, not an account
    field :guest, :boolean, virtual: true, default: false

    has_many :identities, Cab.Accounts.Identity

    timestamps(type: :utc_datetime)
  end

  def changeset(user, attrs) do
    user
    |> cast(attrs, [:username, :name, :name_en, :email])
    |> validate_required([:username])
    # the columns' own limit: a refusal, never a crash at insert
    |> validate_length(:username, max: 255)
    |> validate_length(:name, max: 255)
    |> validate_length(:name_en, max: 255)
    |> validate_length(:email, max: 255)
    |> unique_constraint(:username)
  end

  @doc """
  The name people see for `user` on a page in `locale`: in English the
  English name when there is one, else the name, else the username.
  The engine, results and exports keep the name itself.
  """
  def display_name(user, locale \\ nil)

  def display_name(%{name_en: en}, "en") when is_binary(en) and en != "",
    do: en

  def display_name(user, _locale), do: present(user.name) || user.username

  defp present(text) when is_binary(text) and text != "", do: text
  defp present(_text), do: nil

  # node_user_id links to the engine and is only ever set by the server
  def node_changeset(user, node_user_id) do
    user
    |> Ecto.Changeset.change(node_user_id: node_user_id)
    |> unique_constraint(:node_user_id)
  end
end
