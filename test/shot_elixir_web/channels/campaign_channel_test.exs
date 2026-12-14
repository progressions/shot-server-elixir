defmodule ShotElixirWeb.CampaignChannelTest do
  use ShotElixirWeb.ChannelCase, async: true
  import ShotElixir.Factory

  alias ShotElixirWeb.CampaignChannel
  alias ShotElixir.Guardian

  setup do
    user = insert(:user)
    campaign = insert(:campaign)
    insert(:campaign_user, user: user, campaign: campaign)

    {:ok, token, _claims} = Guardian.encode_and_sign(user)
    {:ok, socket} = connect(ShotElixirWeb.UserSocket, %{"token" => token})
    {:ok, socket: socket, user: user, campaign: campaign}
  end

  describe "join/3" do
    test "authorized user can join campaign channel", %{socket: socket, campaign: campaign} do
      {:ok, reply, _socket} =
        subscribe_and_join(socket, CampaignChannel, "campaign:#{campaign.id}")

      assert reply == %{status: "ok"}
    end

    test "unauthorized user cannot join campaign channel", %{socket: socket} do
      other_campaign = insert(:campaign)

      assert {:error, %{reason: "unauthorized"}} =
               subscribe_and_join(socket, CampaignChannel, "campaign:#{other_campaign.id}")
    end

    test "invalid campaign ID returns error", %{socket: socket} do
      assert {:error, %{reason: "unauthorized"}} =
               subscribe_and_join(socket, CampaignChannel, "campaign:invalid-id")
    end
  end

  describe "handle_info/2 - broadcast_update" do
    test "broadcasts update to all connected clients", %{socket: socket, campaign: campaign} do
      {:ok, _reply, _socket} =
        subscribe_and_join(socket, CampaignChannel, "campaign:#{campaign.id}")

      # Simulate a broadcast
      CampaignChannel.broadcast_update(campaign.id, "test_event", %{data: "test"})

      assert_push "test_event", %{data: "test", timestamp: _}
    end

    test "broadcast includes timestamp", %{socket: socket, campaign: campaign} do
      {:ok, _reply, _socket} =
        subscribe_and_join(socket, CampaignChannel, "campaign:#{campaign.id}")

      CampaignChannel.broadcast_update(campaign.id, "test_event", %{})

      assert_push "test_event", %{timestamp: timestamp}
      assert is_binary(timestamp) or is_struct(timestamp, DateTime)
    end
  end

  describe "broadcast_character_change/3" do
    test "broadcasts character created event", %{socket: socket, campaign: campaign} do
      {:ok, _reply, _socket} =
        subscribe_and_join(socket, CampaignChannel, "campaign:#{campaign.id}")

      character = insert(:character, campaign: campaign)
      CampaignChannel.broadcast_character_change(campaign.id, character.id, "created")

      assert_push "character_created", %{
        character_id: character_id,
        action: "created",
        timestamp: _
      }

      assert character_id == character.id
    end

    test "broadcasts character updated event", %{socket: socket, campaign: campaign} do
      {:ok, _reply, _socket} =
        subscribe_and_join(socket, CampaignChannel, "campaign:#{campaign.id}")

      character = insert(:character, campaign: campaign)
      CampaignChannel.broadcast_character_change(campaign.id, character.id, "updated")

      assert_push "character_updated", %{
        character_id: character_id,
        action: "updated",
        timestamp: _
      }

      assert character_id == character.id
    end

    test "broadcasts character deleted event", %{socket: socket, campaign: campaign} do
      {:ok, _reply, _socket} =
        subscribe_and_join(socket, CampaignChannel, "campaign:#{campaign.id}")

      character = insert(:character, campaign: campaign)
      CampaignChannel.broadcast_character_change(campaign.id, character.id, "deleted")

      assert_push "character_deleted", %{
        character_id: character_id,
        action: "deleted",
        timestamp: _
      }

      assert character_id == character.id
    end
  end

  describe "broadcast_location_connections_update/2" do
    test "broadcasts location connections to campaign channel", %{
      socket: socket,
      campaign: campaign
    } do
      # Create fight and locations BEFORE joining channel to avoid extra broadcast noise
      fight = insert(:fight, campaign: campaign)
      {:ok, location1} = ShotElixir.Fights.create_fight_location(fight.id, %{"name" => "Kitchen"})
      {:ok, location2} = ShotElixir.Fights.create_fight_location(fight.id, %{"name" => "Bar"})

      {:ok, _connection} =
        ShotElixir.Fights.create_fight_location_connection(fight.id, %{
          "from_location_id" => location1.id,
          "to_location_id" => location2.id,
          "bidirectional" => true
        })

      # Now join the channel
      {:ok, _reply, _socket} =
        subscribe_and_join(socket, CampaignChannel, "campaign:#{campaign.id}")

      # Broadcast the update
      CampaignChannel.broadcast_location_connections_update(campaign.id, fight.id)

      # Assert we receive the push with location_connections and fight_id
      assert_push "message", %{location_connections: connections, fight_id: received_fight_id}

      assert received_fight_id == fight.id
      assert is_list(connections)
      assert length(connections) == 1
    end

    test "broadcasts empty list when no connections exist", %{socket: socket, campaign: campaign} do
      # Create fight BEFORE joining channel to avoid extra broadcast noise
      fight = insert(:fight, campaign: campaign)

      # Now join the channel
      {:ok, _reply, _socket} =
        subscribe_and_join(socket, CampaignChannel, "campaign:#{campaign.id}")

      CampaignChannel.broadcast_location_connections_update(campaign.id, fight.id)

      assert_push "message", %{location_connections: connections, fight_id: received_fight_id}

      assert connections == []
      assert received_fight_id == fight.id
    end
  end

  describe "authorization" do
    test "admin can join any campaign channel while non-member gamemaster cannot", %{
      socket: _socket
    } do
      other_campaign = insert(:campaign)

      gm_user = insert(:user, gamemaster: true)
      {:ok, gm_token, _claims} = Guardian.encode_and_sign(gm_user)
      {:ok, gm_socket} = connect(ShotElixirWeb.UserSocket, %{"token" => gm_token})

      assert {:error, %{reason: "unauthorized"}} =
               subscribe_and_join(gm_socket, CampaignChannel, "campaign:#{other_campaign.id}")

      admin_user = insert(:user, admin: true)
      {:ok, admin_token, _claims} = Guardian.encode_and_sign(admin_user)
      {:ok, admin_socket} = connect(ShotElixirWeb.UserSocket, %{"token" => admin_token})

      {:ok, reply, _socket} =
        subscribe_and_join(admin_socket, CampaignChannel, "campaign:#{other_campaign.id}")

      assert reply == %{status: "ok"}
    end

    test "regular user needs campaign membership", %{socket: _socket} do
      other_user = insert(:user)
      other_campaign = insert(:campaign)

      {:ok, token, _claims} = Guardian.encode_and_sign(other_user)
      {:ok, other_socket} = connect(ShotElixirWeb.UserSocket, %{"token" => token})

      # Without membership
      assert {:error, %{reason: "unauthorized"}} =
               subscribe_and_join(other_socket, CampaignChannel, "campaign:#{other_campaign.id}")

      # With membership
      insert(:campaign_user, user: other_user, campaign: other_campaign)

      {:ok, reply, _socket} =
        subscribe_and_join(other_socket, CampaignChannel, "campaign:#{other_campaign.id}")

      assert reply == %{status: "ok"}
    end
  end
end
