defmodule ShotElixirWeb.Api.V2.FightController do
  use ShotElixirWeb, :controller

  alias ShotElixir.Fights
  alias ShotElixir.Fights.Fight
  alias ShotElixir.Campaigns
  alias ShotElixir.Parties
  alias ShotElixir.Guardian
  alias ShotElixir.Discord.Notifications

  action_fallback ShotElixirWeb.FallbackController

  # GET /api/v2/fights
  def index(conn, params) do
    current_user = Guardian.Plug.current_resource(conn)

    # Get current campaign from user or params
    campaign_id = current_user.current_campaign_id || params["campaign_id"]

    unless campaign_id do
      conn
      |> put_status(:unprocessable_entity)
      |> json(%{error: "No active campaign selected"})
    else
      case authorize_campaign_view(campaign_id, current_user) do
        :ok ->
          fights_data = Fights.list_campaign_fights(campaign_id, params, current_user)

          # Determine if this is an autocomplete request
          is_autocomplete = params["autocomplete"] == "true" || params["autocomplete"] == true

          conn
          |> put_view(ShotElixirWeb.Api.V2.FightView)
          |> render("index.json",
            fights: fights_data.fights,
            meta: fights_data.meta,
            seasons: fights_data.seasons,
            is_autocomplete: is_autocomplete
          )

        {:error, :not_found} ->
          conn
          |> put_status(:not_found)
          |> json(%{error: "Campaign not found"})
      end
    end
  end

  # GET /api/v2/fights/:id
  def show(conn, %{"id" => id}) do
    current_user = Guardian.Plug.current_resource(conn)
    fight = Fights.get_fight_with_shots(id)

    with %Fight{} <- fight,
         :ok <- authorize_campaign_view(fight.campaign_id, current_user) do
      conn
      |> put_view(ShotElixirWeb.Api.V2.FightView)
      |> render("show.json", fight: fight)
    else
      _ ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Fight not found"})
    end
  end

  # POST /api/v2/fights
  def create(conn, %{"fight" => fight_params}) do
    current_user = Guardian.Plug.current_resource(conn)
    campaign_id = current_user.current_campaign_id || fight_params["campaign_id"]

    unless campaign_id do
      conn
      |> put_status(:unprocessable_entity)
      |> json(%{error: "No active campaign selected"})
    else
      campaign = Campaigns.get_campaign_basic(campaign_id)

      cond do
        is_nil(campaign) ->
          conn
          |> put_status(:not_found)
          |> json(%{error: "Campaign not found"})

        not (campaign.user_id == current_user.id || current_user.admin ||
                 (current_user.gamemaster && Campaigns.is_member?(campaign.id, current_user.id))) ->
          conn
          |> put_status(:forbidden)
          |> json(%{error: "Only gamemaster can create fights"})

        true ->
          # Handle JSON string parameters (Rails compatibility)
          parsed_params = parse_json_params(fight_params)

          params =
            parsed_params
            |> Map.put("campaign_id", campaign_id)
            |> Map.put("user_id", current_user.id)

          case Fights.create_fight(params) do
            {:ok, fight} ->
              # Broadcast reload signal to campaign channel (Rails compatible)
              ShotElixirWeb.CampaignChannel.broadcast_entity_reload(campaign_id, "Fight")

              # Handle image upload if present
              case conn.params["image"] do
                %Plug.Upload{} = upload ->
                  case ShotElixir.Services.ImagekitService.upload_plug(upload) do
                    {:ok, upload_result} ->
                      case ShotElixir.ActiveStorage.attach_image("Fight", fight.id, upload_result) do
                        {:ok, _attachment} ->
                          fight = Fights.get_fight(fight.id)

                          conn
                          |> put_status(:created)
                          |> put_view(ShotElixirWeb.Api.V2.FightView)
                          |> render("show.json", fight: fight)

                        {:error, _changeset} ->
                          conn
                          |> put_status(:created)
                          |> put_view(ShotElixirWeb.Api.V2.FightView)
                          |> render("show.json", fight: fight)
                      end

                    {:error, _reason} ->
                      conn
                      |> put_status(:created)
                      |> put_view(ShotElixirWeb.Api.V2.FightView)
                      |> render("show.json", fight: fight)
                  end

                _ ->
                  conn
                  |> put_status(:created)
                  |> put_view(ShotElixirWeb.Api.V2.FightView)
                  |> render("show.json", fight: fight)
              end

            {:error, %Ecto.Changeset{} = changeset} ->
              conn
              |> put_status(:unprocessable_entity)
              |> put_view(ShotElixirWeb.Api.V2.FightView)
              |> render("error.json", changeset: changeset)
          end
      end
    end
  end

  # PATCH/PUT /api/v2/fights/:id
  def update(conn, %{"id" => id, "fight" => fight_params}) do
    current_user = Guardian.Plug.current_resource(conn)

    with %Fight{} = fight <- Fights.get_fight(id),
         :ok <- authorize_fight_edit(fight, current_user) do
      # Handle image upload if present
      case conn.params["image"] do
        %Plug.Upload{} = upload ->
          # Upload image to ImageKit
          case ShotElixir.Services.ImagekitService.upload_plug(upload) do
            {:ok, upload_result} ->
              # Attach image to fight via ActiveStorage
              case ShotElixir.ActiveStorage.attach_image("Fight", fight.id, upload_result) do
                {:ok, _attachment} ->
                  # Reload fight to get fresh data after image attachment
                  fight = Fights.get_fight(fight.id)
                  # Continue with fight update
                  case Fights.update_fight(fight, parse_json_params(fight_params)) do
                    {:ok, updated_fight} ->
                      Notifications.maybe_notify_discord(updated_fight)

                      conn
                      |> put_view(ShotElixirWeb.Api.V2.FightView)
                      |> render("show.json", fight: updated_fight)

                    {:error, changeset} ->
                      conn
                      |> put_status(:unprocessable_entity)
                      |> put_view(ShotElixirWeb.Api.V2.FightView)
                      |> render("error.json", changeset: changeset)
                  end

                {:error, changeset} ->
                  conn
                  |> put_status(:unprocessable_entity)
                  |> put_view(ShotElixirWeb.Api.V2.FightView)
                  |> render("error.json", changeset: changeset)
              end

            {:error, reason} ->
              conn
              |> put_status(:unprocessable_entity)
              |> json(%{error: "Failed to upload image: #{inspect(reason)}"})
          end

        _ ->
          # No image upload, just update fight
          case Fights.update_fight(fight, parse_json_params(fight_params)) do
            {:ok, updated_fight} ->
              Notifications.maybe_notify_discord(updated_fight)

              conn
              |> put_view(ShotElixirWeb.Api.V2.FightView)
              |> render("show.json", fight: updated_fight)

            {:error, %Ecto.Changeset{} = changeset} ->
              conn
              |> put_status(:unprocessable_entity)
              |> put_view(ShotElixirWeb.Api.V2.FightView)
              |> render("error.json", changeset: changeset)
          end
      end
    else
      nil ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Fight not found"})

      {:error, :forbidden} ->
        conn
        |> put_status(:forbidden)
        |> json(%{error: "Only gamemaster can update fights"})

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Fight not found"})
    end
  end

  # DELETE /api/v2/fights/:id
  def delete(conn, %{"id" => id}) do
    current_user = Guardian.Plug.current_resource(conn)

    with %Fight{} = fight <- Fights.get_fight(id),
         :ok <- authorize_fight_edit(fight, current_user),
         {:ok, _} <- Fights.delete_fight(fight) do
      send_resp(conn, :no_content, "")
    else
      nil ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Fight not found"})

      {:error, :forbidden} ->
        conn
        |> put_status(:forbidden)
        |> json(%{error: "Only gamemaster can delete fights"})

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Fight not found"})

      {:error, reason} ->
        {:error, reason}
    end
  end

  # PATCH /api/v2/fights/:id/touch
  def touch(conn, %{"fight_id" => id}) do
    current_user = Guardian.Plug.current_resource(conn)

    with %Fight{} = fight <- Fights.get_fight(id),
         :ok <- authorize_fight_edit(fight, current_user),
         {:ok, fight} <- Fights.touch_fight(fight) do
      conn
      |> put_view(ShotElixirWeb.Api.V2.FightView)
      |> render("show.json", fight: fight)
    else
      nil ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Fight not found"})

      {:error, :forbidden} ->
        conn
        |> put_status(:forbidden)
        |> json(%{error: "Only gamemaster can touch fights"})

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Fight not found"})

      {:error, reason} ->
        {:error, reason}
    end
  end

  # PATCH /api/v2/fights/:id/end_fight
  def end_fight(conn, %{"fight_id" => id}) do
    current_user = Guardian.Plug.current_resource(conn)

    with %Fight{} = fight <- Fights.get_fight(id),
         :ok <- authorize_fight_edit(fight, current_user),
         {:ok, fight} <- Fights.end_fight(fight) do
      conn
      |> put_view(ShotElixirWeb.Api.V2.FightView)
      |> render("show.json", fight: fight)
    else
      nil ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Fight not found"})

      {:error, :forbidden} ->
        conn
        |> put_status(:forbidden)
        |> json(%{error: "Only gamemaster can end fights"})

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Fight not found"})

      {:error, reason} ->
        {:error, reason}
    end
  end

  # PATCH /api/v2/fights/:id/reset
  def reset(conn, %{"fight_id" => id} = params) do
    current_user = Guardian.Plug.current_resource(conn)
    delete_events = params["delete_events"] == true || params["delete_events"] == "true"

    with %Fight{} = fight <- Fights.get_fight(id),
         :ok <- authorize_fight_edit(fight, current_user),
         {:ok, fight} <- Fights.reset_fight(fight, delete_events: delete_events) do
      conn
      |> put_view(ShotElixirWeb.Api.V2.FightView)
      |> render("show.json", fight: fight)
    else
      nil ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Fight not found"})

      {:error, :forbidden} ->
        conn
        |> put_status(:forbidden)
        |> json(%{error: "Only gamemaster can reset fights"})

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Fight not found"})

      {:error, reason} ->
        {:error, reason}
    end
  end

  # POST /api/v2/fights/:id/add_party
  @doc """
  Adds all characters and vehicles from a party to a fight.
  Uses the party's memberships to determine which characters/vehicles to add.
  """
  def add_party(conn, %{"fight_id" => fight_id, "party_id" => party_id}) do
    current_user = Guardian.Plug.current_resource(conn)

    with {:fight, %Fight{} = fight} <- {:fight, Fights.get_fight_with_shots(fight_id)},
         :ok <- authorize_fight_edit(fight, current_user),
         {:party, party} when not is_nil(party) <- {:party, Parties.get_party(party_id)},
         :ok <- authorize_party_access(party, fight) do
      # Get character_ids from party memberships
      new_character_ids =
        party.memberships
        |> Enum.filter(& &1.character_id)
        |> Enum.map(& &1.character_id)

      # Get vehicle_ids from party memberships
      new_vehicle_ids =
        party.memberships
        |> Enum.filter(& &1.vehicle_id)
        |> Enum.map(& &1.vehicle_id)

      # Get existing character_ids and vehicle_ids from the fight (already loaded)
      existing_character_ids =
        fight.shots
        |> Enum.filter(& &1.character_id)
        |> Enum.map(& &1.character_id)

      existing_vehicle_ids =
        fight.shots
        |> Enum.filter(& &1.vehicle_id)
        |> Enum.map(& &1.vehicle_id)

      # Combine existing and new IDs
      combined_character_ids = existing_character_ids ++ new_character_ids
      combined_vehicle_ids = existing_vehicle_ids ++ new_vehicle_ids

      # Update the fight with the combined character/vehicle IDs
      case Fights.update_fight(fight, %{
             "character_ids" => combined_character_ids,
             "vehicle_ids" => combined_vehicle_ids
           }) do
        {:ok, updated_fight} ->
          conn
          |> put_view(ShotElixirWeb.Api.V2.FightView)
          |> render("show.json", fight: updated_fight)

        {:error, changeset} ->
          conn
          |> put_status(:unprocessable_entity)
          |> put_view(ShotElixirWeb.Api.V2.FightView)
          |> render("error.json", changeset: changeset)
      end
    else
      {:fight, nil} ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Fight not found"})

      {:party, nil} ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Party not found"})

      {:error, :forbidden} ->
        conn
        |> put_status(:forbidden)
        |> json(%{error: "Only gamemaster can add parties to fights"})

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Fight not found"})

      {:error, :party_not_in_campaign} ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Party not found"})
    end
  end

  # Verify party belongs to the same campaign as the fight
  defp authorize_party_access(party, fight) do
    if party.campaign_id == fight.campaign_id do
      :ok
    else
      {:error, :party_not_in_campaign}
    end
  end

  # Custom endpoints
  def remove_image(conn, %{"fight_id" => id}) do
    current_user = Guardian.Plug.current_resource(conn)

    with %Fight{} = fight <- Fights.get_fight(id),
         :ok <- authorize_fight_edit(fight, current_user) do
      # Remove image from ActiveStorage
      case ShotElixir.ActiveStorage.delete_image("Fight", fight.id) do
        {:ok, _} ->
          # Reload fight to get fresh data after image removal
          updated_fight = Fights.get_fight(fight.id)

          conn
          |> put_view(ShotElixirWeb.Api.V2.FightView)
          |> render("show.json", fight: updated_fight)

        {:error, changeset} ->
          conn
          |> put_status(:unprocessable_entity)
          |> put_view(ShotElixirWeb.Api.V2.FightView)
          |> render("error.json", changeset: changeset)
      end
    else
      nil -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  defp authorize_campaign_view(campaign_id, user) do
    case Campaigns.get_campaign_basic(campaign_id) do
      nil ->
        {:error, :not_found}

      campaign ->
        cond do
          campaign.user_id == user.id -> :ok
          user.admin -> :ok
          Campaigns.is_member?(campaign.id, user.id) -> :ok
          true -> {:error, :not_found}
        end
    end
  end

  defp authorize_fight_edit(fight, user) do
    case Campaigns.get_campaign_basic(fight.campaign_id) do
      nil ->
        {:error, :not_found}

      campaign ->
        # For cross-campaign security, return :not_found for non-members, :forbidden for members
        cond do
          campaign.user_id == user.id -> :ok
          user.admin -> :ok
          user.gamemaster && Campaigns.is_member?(campaign.id, user.id) -> :ok
          Campaigns.is_member?(campaign.id, user.id) -> {:error, :forbidden}
          true -> {:error, :not_found}
        end
    end
  end

  # Handle JSON string parameters for Rails compatibility
  defp parse_json_params(params) when is_binary(params) do
    case Jason.decode(params) do
      {:ok, decoded} -> decoded
      {:error, _} -> params
    end
  end

  defp parse_json_params(params), do: params
end
