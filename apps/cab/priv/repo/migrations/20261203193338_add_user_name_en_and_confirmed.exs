defmodule Cab.Repo.Migrations.AddUserNameEnAndConfirmed do
  use Ecto.Migration

  # a person's name in English (Latin letters), optional, shown on
  # English pages; and when they confirmed how their name shows - until
  # then cab asks them once (the provider's name is only a guess)
  def change do
    alter table(:users) do
      add :name_en, :string
      add :name_confirmed_at, :utc_datetime
    end
  end
end
