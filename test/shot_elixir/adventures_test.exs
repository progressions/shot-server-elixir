defmodule ShotElixir.AdventuresTest do
  use ShotElixir.DataCase, async: true

  alias ShotElixir.Adventures
  alias ShotElixir.Adventures.{Adventure, AdventureCharacter, AdventureVillain, AdventureFight}
  alias ShotElixir.Campaigns
  alias ShotElixir.Characters
  alias ShotElixir.Fights
  alias ShotElixir.Repo

  setup do
    {:ok, user} =
      ShotElixir.Accounts.create_user(%{
        email: "adventures_test@example.com",
        password: "password123",
        first_name: "Test",
        last_name: "User",
        gamemaster: true
      })

    {:ok, campaign} =
      Campaigns.create_campaign(%{
        name: "Adventures Test Campaign",
        user_id: user.id
      })

    {:ok, user: user, campaign: campaign}
  end

  describe "create_adventure/1" do
    test "creates adventure with valid attrs", %{campaign: campaign, user: user} do
      attrs = %{
        name: "Chicago On Fire",
        description: "A blazing adventure",
        season: 1,
        campaign_id: campaign.id,
        user_id: user.id
      }

      assert {:ok, adventure} = Adventures.create_adventure(attrs)
      assert adventure.name == "Chicago On Fire"
      assert adventure.description == "A blazing adventure"
      assert adventure.season == 1
      assert adventure.campaign_id == campaign.id
      assert adventure.active == true
    end

    test "fails without required name", %{campaign: campaign, user: user} do
      attrs = %{
        campaign_id: campaign.id,
        user_id: user.id
      }

      assert {:error, changeset} = Adventures.create_adventure(attrs)
      assert "can't be blank" in errors_on(changeset).name
    end
  end

  describe "update_adventure/2" do
    test "updates adventure with valid attrs", %{campaign: campaign, user: user} do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Original Name",
          campaign_id: campaign.id,
          user_id: user.id
        })

      assert {:ok, updated} =
               Adventures.update_adventure(adventure, %{
                 name: "Updated Name",
                 description: "New description",
                 season: 2
               })

      assert updated.name == "Updated Name"
      assert updated.description == "New description"
      assert updated.season == 2
    end
  end

  describe "delete_adventure/1" do
    test "hard deletes the adventure from the database", %{campaign: campaign, user: user} do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Adventure to Delete",
          campaign_id: campaign.id,
          user_id: user.id
        })

      assert {:ok, _} = Adventures.delete_adventure(adventure)

      # Adventure should be completely gone from the database
      assert Repo.get(Adventure, adventure.id) == nil
    end

    test "deletes associated character relationships", %{campaign: campaign, user: user} do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Adventure with Characters",
          campaign_id: campaign.id,
          user_id: user.id
        })

      {:ok, character} =
        Characters.create_character(%{
          name: "Hero",
          campaign_id: campaign.id
        })

      # Add character as hero
      {:ok, _} = Adventures.add_character(adventure, character.id)

      assert {:ok, _} = Adventures.delete_adventure(adventure)

      # Adventure character relationship should be deleted
      assert Repo.all(
               from ac in AdventureCharacter,
                 where: ac.adventure_id == ^adventure.id
             ) == []
    end

    test "deletes associated villain relationships", %{campaign: campaign, user: user} do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Adventure with Villains",
          campaign_id: campaign.id,
          user_id: user.id
        })

      {:ok, character} =
        Characters.create_character(%{
          name: "Villain",
          campaign_id: campaign.id
        })

      # Add character as villain
      {:ok, _} = Adventures.add_villain(adventure, character.id)

      assert {:ok, _} = Adventures.delete_adventure(adventure)

      # Adventure villain relationship should be deleted
      assert Repo.all(
               from av in AdventureVillain,
                 where: av.adventure_id == ^adventure.id
             ) == []
    end
  end

  describe "add_character/2" do
    test "adds a character as hero to adventure", %{campaign: campaign, user: user} do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Test Adventure",
          campaign_id: campaign.id,
          user_id: user.id
        })

      {:ok, character} =
        Characters.create_character(%{
          name: "Test Hero",
          campaign_id: campaign.id
        })

      assert {:ok, updated_adventure} = Adventures.add_character(adventure, character.id)
      assert character.id in updated_adventure.character_ids
    end
  end

  describe "remove_character/2" do
    test "removes a character from adventure heroes", %{campaign: campaign, user: user} do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Test Adventure",
          campaign_id: campaign.id,
          user_id: user.id
        })

      {:ok, character} =
        Characters.create_character(%{
          name: "Test Hero",
          campaign_id: campaign.id
        })

      {:ok, adventure} = Adventures.add_character(adventure, character.id)
      assert character.id in adventure.character_ids

      assert {:ok, updated_adventure} = Adventures.remove_character(adventure, character.id)
      refute character.id in updated_adventure.character_ids
    end
  end

  describe "add_villain/2" do
    test "adds a character as villain to adventure", %{campaign: campaign, user: user} do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Test Adventure",
          campaign_id: campaign.id,
          user_id: user.id
        })

      {:ok, character} =
        Characters.create_character(%{
          name: "Test Villain",
          campaign_id: campaign.id
        })

      assert {:ok, updated_adventure} = Adventures.add_villain(adventure, character.id)
      assert character.id in updated_adventure.villain_ids
    end
  end

  describe "remove_villain/2" do
    test "removes a character from adventure villains", %{campaign: campaign, user: user} do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Test Adventure",
          campaign_id: campaign.id,
          user_id: user.id
        })

      {:ok, character} =
        Characters.create_character(%{
          name: "Test Villain",
          campaign_id: campaign.id
        })

      {:ok, adventure} = Adventures.add_villain(adventure, character.id)
      assert character.id in adventure.villain_ids

      assert {:ok, updated_adventure} = Adventures.remove_villain(adventure, character.id)
      refute character.id in updated_adventure.villain_ids
    end
  end

  describe "add_fight/2" do
    test "adds a fight to adventure", %{campaign: campaign, user: user} do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Test Adventure",
          campaign_id: campaign.id,
          user_id: user.id
        })

      {:ok, fight} =
        Fights.create_fight(%{
          name: "Test Fight",
          campaign_id: campaign.id
        })

      assert {:ok, updated_adventure} = Adventures.add_fight(adventure, fight.id)
      assert fight.id in updated_adventure.fight_ids
    end
  end

  describe "remove_fight/2" do
    test "removes a fight from adventure", %{campaign: campaign, user: user} do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Test Adventure",
          campaign_id: campaign.id,
          user_id: user.id
        })

      {:ok, fight} =
        Fights.create_fight(%{
          name: "Test Fight",
          campaign_id: campaign.id
        })

      {:ok, adventure} = Adventures.add_fight(adventure, fight.id)
      assert fight.id in adventure.fight_ids

      assert {:ok, updated_adventure} = Adventures.remove_fight(adventure, fight.id)
      refute fight.id in updated_adventure.fight_ids
    end
  end

  describe "duplicate_adventure/1" do
    test "duplicates adventure with new unique name", %{campaign: campaign, user: user} do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Original Adventure",
          description: "The original description",
          season: 1,
          campaign_id: campaign.id,
          user_id: user.id
        })

      assert {:ok, duplicated} = Adventures.duplicate_adventure(adventure)
      assert duplicated.id != adventure.id
      assert duplicated.name == "Original Adventure (1)"
      assert duplicated.description == adventure.description
      assert duplicated.season == adventure.season
      assert duplicated.campaign_id == adventure.campaign_id
    end

    test "copies character associations", %{campaign: campaign, user: user} do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Adventure with Characters",
          campaign_id: campaign.id,
          user_id: user.id
        })

      {:ok, character} =
        Characters.create_character(%{
          name: "Hero",
          campaign_id: campaign.id
        })

      {:ok, _} = Adventures.add_character(adventure, character.id)

      assert {:ok, duplicated} = Adventures.duplicate_adventure(adventure)
      assert character.id in duplicated.character_ids
    end

    test "copies villain associations", %{campaign: campaign, user: user} do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Adventure with Villains",
          campaign_id: campaign.id,
          user_id: user.id
        })

      {:ok, character} =
        Characters.create_character(%{
          name: "Villain",
          campaign_id: campaign.id
        })

      {:ok, _} = Adventures.add_villain(adventure, character.id)

      assert {:ok, duplicated} = Adventures.duplicate_adventure(adventure)
      assert character.id in duplicated.villain_ids
    end

    test "copies fight associations", %{campaign: campaign, user: user} do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Adventure with Fights",
          campaign_id: campaign.id,
          user_id: user.id
        })

      {:ok, fight} =
        Fights.create_fight(%{
          name: "Epic Battle",
          campaign_id: campaign.id
        })

      {:ok, _} = Adventures.add_fight(adventure, fight.id)

      assert {:ok, duplicated} = Adventures.duplicate_adventure(adventure)
      assert fight.id in duplicated.fight_ids
    end

    test "generates unique name when copy already exists", %{campaign: campaign, user: user} do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Test Adventure",
          campaign_id: campaign.id,
          user_id: user.id
        })

      # Create first copy
      {:ok, copy1} = Adventures.duplicate_adventure(adventure)
      assert copy1.name == "Test Adventure (1)"

      # Create second copy - should get a different name
      {:ok, copy2} = Adventures.duplicate_adventure(adventure)
      assert copy2.name == "Test Adventure (2)"
    end
  end

  describe "list_campaign_adventures/3" do
    test "returns paginated adventures for campaign", %{campaign: campaign, user: user} do
      for i <- 1..5 do
        {:ok, _} =
          Adventures.create_adventure(%{
            name: "Adventure #{i}",
            campaign_id: campaign.id,
            user_id: user.id
          })
      end

      result = Adventures.list_campaign_adventures(campaign.id, %{"page" => 1, "per_page" => 3})

      assert length(result.adventures) == 3
      assert result.meta.total_count == 5
      assert result.meta.total_pages == 2
    end

    test "filters hidden adventures by default", %{campaign: campaign, user: user} do
      {:ok, _visible} =
        Adventures.create_adventure(%{
          name: "Visible Adventure",
          campaign_id: campaign.id,
          user_id: user.id,
          active: true
        })

      {:ok, _hidden} =
        Adventures.create_adventure(%{
          name: "Hidden Adventure",
          campaign_id: campaign.id,
          user_id: user.id,
          active: false
        })

      result = Adventures.list_campaign_adventures(campaign.id, %{}, %{})

      assert length(result.adventures) == 1
      assert hd(result.adventures).name == "Visible Adventure"
    end
  end

  describe "association sync query count" do
    test "update_adventure/2 does not reload or broadcast per added association", %{
      campaign: campaign,
      user: user
    } do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Batch Sync Adventure",
          campaign_id: campaign.id,
          user_id: user.id
        })

      heroes =
        for i <- 1..5 do
          {:ok, c} = Characters.create_character(%{name: "Hero #{i}", campaign_id: campaign.id})
          c.id
        end

      villains =
        for i <- 1..5 do
          {:ok, c} =
            Characters.create_character(%{name: "Villain #{i}", campaign_id: campaign.id})

          c.id
        end

      fights =
        for i <- 1..5 do
          {:ok, f} = Fights.create_fight(%{name: "Fight #{i}", campaign_id: campaign.id})
          f.id
        end

      {queries, {:ok, updated}} =
        count_queries(fn ->
          Adventures.update_adventure(adventure, %{
            "character_ids" => heroes,
            "villain_ids" => villains,
            "fight_ids" => fights
          })
        end)

      assert length(updated.adventure_characters) == 5
      assert length(updated.adventure_villains) == 5
      assert length(updated.adventure_fights) == 5
      # 1 update + 3 existing-list reads + 15 inserts + 1 final preload batch (~30 total).
      # Before the fix, each of the 15 add_* calls also reloaded the adventure twice (>220 queries).
      assert queries < 50

      {dup_queries, {:ok, duplicated}} =
        count_queries(fn ->
          Adventures.duplicate_adventure(updated)
        end)

      assert length(duplicated.character_ids) == 5
      assert length(duplicated.villain_ids) == 5
      assert length(duplicated.fight_ids) == 5
      assert dup_queries < 60
    end

    test "update_adventure/2 uses ID-only selects and bulk Repo.delete_all when swapping or removing associations",
         %{campaign: campaign, user: user} do
      {:ok, adventure} =
        Adventures.create_adventure(%{
          name: "Bulk Delete Sync Adventure",
          campaign_id: campaign.id,
          user_id: user.id
        })

      heroes =
        for i <- 1..6 do
          {:ok, c} = Characters.create_character(%{name: "Hero #{i}", campaign_id: campaign.id})
          c.id
        end

      villains =
        for i <- 1..6 do
          {:ok, c} =
            Characters.create_character(%{name: "Villain #{i}", campaign_id: campaign.id})

          c.id
        end

      fights =
        for i <- 1..6 do
          {:ok, f} = Fights.create_fight(%{name: "Fight #{i}", campaign_id: campaign.id})
          f.id
        end

      {:ok, populated} =
        Adventures.update_adventure(adventure, %{
          "character_ids" => Enum.take(heroes, 5),
          "villain_ids" => Enum.take(villains, 5),
          "fight_ids" => Enum.take(fights, 5)
        })

      # Swap: keep 1, remove 4, add 1 across all three association types (12 removals, 3 inserts).
      # Should execute only 3 bulk DELETE queries (one per join table) instead of 12 individual deletes,
      # and avoid preloading full character/fight structs during sync_*.
      {swap_sqls, {:ok, swapped}} =
        capture_queries(fn ->
          Adventures.update_adventure(populated, %{
            "character_ids" => [hd(heroes), List.last(heroes)],
            "villain_ids" => [hd(villains), List.last(villains)],
            "fight_ids" => [hd(fights), List.last(fights)]
          })
        end)

      assert Enum.map(swapped.adventure_characters, & &1.character_id) |> MapSet.new() ==
               MapSet.new([hd(heroes), List.last(heroes)])

      assert Enum.map(swapped.adventure_villains, & &1.character_id) |> MapSet.new() ==
               MapSet.new([hd(villains), List.last(villains)])

      assert Enum.map(swapped.adventure_fights, & &1.fight_id) |> MapSet.new() ==
               MapSet.new([hd(fights), List.last(fights)])

      delete_count = Enum.count(swap_sqls, &String.starts_with?(&1, "DELETE"))
      assert delete_count == 3
      assert length(swap_sqls) <= 22

      # No-op sync: same IDs should issue zero DELETE and zero INSERT queries.
      {noop_sqls, {:ok, unchanged}} =
        capture_queries(fn ->
          Adventures.update_adventure(swapped, %{
            "character_ids" => [hd(heroes), List.last(heroes)],
            "villain_ids" => [hd(villains), List.last(villains)],
            "fight_ids" => [hd(fights), List.last(fights)]
          })
        end)

      assert length(unchanged.adventure_characters) == 2
      assert Enum.count(noop_sqls, &String.starts_with?(&1, "DELETE")) == 0
      assert Enum.count(noop_sqls, &String.starts_with?(&1, "INSERT")) == 0
      assert length(noop_sqls) <= 16

      # Clear all associations: 6 removals across 3 tables -> 3 bulk DELETEs, zero INSERTs.
      {clear_sqls, {:ok, cleared}} =
        capture_queries(fn ->
          Adventures.update_adventure(unchanged, %{
            "character_ids" => [],
            "villain_ids" => [],
            "fight_ids" => []
          })
        end)

      assert cleared.adventure_characters == []
      assert cleared.adventure_villains == []
      assert cleared.adventure_fights == []
      assert Enum.count(clear_sqls, &String.starts_with?(&1, "DELETE")) == 3
      assert Enum.count(clear_sqls, &String.starts_with?(&1, "INSERT")) == 0
      assert length(clear_sqls) <= 15
    end
  end

  defp count_queries(fun) do
    {queries, result} = capture_queries(fun)
    {length(queries), result}
  end

  defp capture_queries(fun) do
    caller = self()
    handler = "adventure-query-count-#{System.unique_integer()}"

    :telemetry.attach(
      handler,
      [:shot_elixir, :repo, :query],
      fn _event, _measurements, meta, _config ->
        if self() == caller, do: send(caller, {:repo_query, meta.query})
      end,
      nil
    )

    try do
      result = fun.()
      {drain_queries([]), result}
    after
      :telemetry.detach(handler)
    end
  end

  defp drain_queries(acc) do
    receive do
      {:repo_query, query} -> drain_queries([query | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
