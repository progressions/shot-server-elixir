defmodule ShotElixirWeb.Api.V2.EncounterController do
  use ShotElixirWeb, :controller

  require Logger
  alias ShotElixir.Fights
  alias ShotElixir.Campaigns
  alias ShotElixir.Guardian
  alias ShotElixir.Repo
  require Ecto.Query
  alias ShotElixir.Services.CombatActionService
  alias ShotElixir.Services.{BoostService, UpCheckService, ChaseActionService}
  alias ShotElixir.Discord.Notifications
  alias ShotElixirWeb.CampaignChannel

  action_fallback ShotElixirWeb.FallbackController

  # GET /api/v2/encounters/:id
  # Returns encounter data using EncounterSerializer
  def show(conn, %{"id" => id}) do
    current_user = Guardian.Plug.current_resource(conn)

    if current_user.current_campaign_id do
      case Campaigns.get_campaign_basic(current_user.current_campaign_id) do
        nil ->
          conn
          |> put_status(:not_found)
          |> json(%{error: "Campaign not found"})

        campaign ->
          if authorize_campaign_access(campaign, current_user) do
            case Fights.get_fight(id) do
              nil ->
                conn
                |> put_status(:not_found)
                |> json(%{error: "Encounter not found"})

              fight ->
                if fight.campaign_id == current_user.current_campaign_id do
                  fight_with_associations = preload_encounter_associations(fight)

                  conn
                  |> put_view(ShotElixirWeb.Api.V2.EncounterView)
                  |> render("show.json", encounter: fight_with_associations)
                else
                  conn
                  |> put_status(:not_found)
                  |> json(%{error: "Encounter not found"})
                end
            end
          else
            conn
            |> put_status(:forbidden)
            |> json(%{error: "Access denied"})
          end
      end
    else
      conn
      |> put_status(:unprocessable_entity)
      |> json(%{error: "No active campaign selected"})
    end
  end

  # PATCH /api/v2/encounters/:encounter_id/act
  # Handles character/vehicle actions with shot costs and fight events
  def act(conn, %{"encounter_id" => fight_id} = params) do
    current_user = Guardian.Plug.current_resource(conn)

    if current_user.current_campaign_id do
      case get_fight(fight_id, current_user.current_campaign_id) do
        {:ok, fight} ->
          if authorize_campaign_modification(fight.campaign_id, current_user) do
            # Save action_id to Fight if provided (defer broadcast until action completes)
            fight =
              if params["action_id"] do
                case Fights.update_fight(fight, %{"action_id" => params["action_id"]},
                       broadcast: false
                     ) do
                  {:ok, updated_fight} -> updated_fight
                  _ -> fight
                end
              else
                fight
              end

            case Fights.get_shot(params["shot_id"]) do
              nil ->
                conn
                |> put_status(:not_found)
                |> json(%{error: "Shot not found"})

              shot ->
                if shot.fight_id == fight.id do
                  # Preload character and vehicle associations
                  shot = ShotElixir.Repo.preload(shot, [:character, :vehicle])

                  # Default shot count
                  shot_cost = params["shots"] || 3
                  entity = shot.character || shot.vehicle
                  entity_name = (entity && entity.name) || "Unknown"

                  # Update fight timestamp without triggering an intermediate full-fight broadcast
                  Fights.touch_fight(fight, broadcast: false)

                  # Process the action (defer broadcast until event is also persisted)
                  case Fights.act_shot(shot, shot_cost, broadcast: false) do
                    {:ok, _updated_shot} ->
                      # Create fight event for the movement (defer broadcast to single encounter broadcast below)
                      case Fights.create_fight_event(
                             %{
                               "fight_id" => fight.id,
                               "event_type" => "movement",
                               "description" => "#{entity_name} spent #{shot_cost} shot(s)",
                               "details" => %{
                                 "shot_cost" => shot_cost,
                                 "shot_id" => shot.id,
                                 "entity_name" => entity_name
                               }
                             },
                             broadcast: false
                           ) do
                        {:ok, _event} ->
                          Logger.info(
                            "#{entity_name} spent #{shot_cost} shot(s) in fight #{fight.id}"
                          )

                          # Return updated encounter with all associations
                          fight_with_associations = preload_encounter_associations(fight)

                          # Broadcast encounter update once to all connected clients
                          CampaignChannel.broadcast_encounter_update(
                            fight.campaign_id,
                            fight_with_associations
                          )

                          # Update Discord fight message if connected
                          Notifications.maybe_notify_discord(fight)

                          conn
                          |> put_view(ShotElixirWeb.Api.V2.EncounterView)
                          |> render("show.json", encounter: fight_with_associations)

                        {:error, changeset} ->
                          conn
                          |> put_status(:bad_request)
                          |> json(%{errors: translate_errors(changeset)})
                      end

                    {:error, changeset} ->
                      conn
                      |> put_status(:bad_request)
                      |> json(%{errors: translate_errors(changeset)})
                  end
                else
                  conn
                  |> put_status(:not_found)
                  |> json(%{error: "Shot not found"})
                end
            end
          else
            conn
            |> put_status(:forbidden)
            |> json(%{error: "Access denied"})
          end

        {:error, :not_found} ->
          conn
          |> put_status(:not_found)
          |> json(%{error: "Encounter not found"})
      end
    else
      conn
      |> put_status(:unprocessable_entity)
      |> json(%{error: "No active campaign selected"})
    end
  end

  # POST /api/v2/encounters/:id/update_initiatives
  # Batch updates shot values with transaction safety
  def update_initiatives(conn, %{"encounter_id" => fight_id} = params) do
    current_user = Guardian.Plug.current_resource(conn)

    if current_user.current_campaign_id do
      case get_fight(fight_id, current_user.current_campaign_id) do
        {:ok, fight} ->
          if authorize_campaign_modification(fight.campaign_id, current_user) do
            shots_data = params["shots"] || []

            Logger.info(
              "🎲 INITIATIVE UPDATE: Updating #{length(shots_data)} shot values for fight #{fight.id}"
            )

            try do
              # Batch-fetch all shots in a single query and update without per-shot broadcasts
              shot_ids = shots_data |> Enum.map(& &1["id"]) |> Enum.reject(&is_nil/1)

              Repo.transaction(fn ->
                shots_by_id =
                  ShotElixir.Fights.Shot
                  |> Ecto.Query.where([s], s.id in ^shot_ids)
                  |> Repo.all()
                  |> Map.new(&{&1.id, &1})

                Enum.each(shots_data, fn shot_data ->
                  case Map.get(shots_by_id, shot_data["id"]) do
                    nil ->
                      Repo.rollback("Shot #{shot_data["id"]} not found")

                    shot ->
                      if shot.fight_id == fight.id do
                        case Fights.update_shot(shot, %{"shot" => shot_data["shot"]},
                               broadcast: false
                             ) do
                          {:ok, _updated_shot} ->
                            Logger.debug("Updated shot #{shot.id} to shot #{shot_data["shot"]}")

                          {:error, changeset} ->
                            Repo.rollback(
                              "Failed to update shot #{shot.id}: #{inspect(changeset.errors)}"
                            )
                        end
                      else
                        Repo.rollback("Shot #{shot.id} does not belong to fight #{fight.id}")
                      end
                  end
                end)
              end)

              # Reload fight from database to get fresh shot data after updates
              case get_fight(fight.id, current_user.current_campaign_id) do
                {:ok, fresh_fight} ->
                  fight_with_associations = preload_encounter_associations(fresh_fight)

                  # Broadcast encounter update once to all connected clients
                  CampaignChannel.broadcast_encounter_update(
                    fresh_fight.campaign_id,
                    fight_with_associations
                  )

                  # Update Discord fight message if connected
                  Notifications.maybe_notify_discord(fresh_fight)

                  conn
                  |> put_view(ShotElixirWeb.Api.V2.EncounterView)
                  |> render("show.json", encounter: fight_with_associations)

                {:error, :not_found} ->
                  conn
                  |> put_status(:internal_server_error)
                  |> json(%{error: "Fight not found after update"})
              end
            rescue
              error ->
                Logger.error("Error updating initiatives: #{inspect(error)}")

                conn
                |> put_status(:internal_server_error)
                |> json(%{error: "Failed to update initiatives"})
            end
          else
            conn
            |> put_status(:forbidden)
            |> json(%{error: "Access denied"})
          end

        {:error, :not_found} ->
          conn
          |> put_status(:not_found)
          |> json(%{error: "Encounter not found"})
      end
    else
      conn
      |> put_status(:unprocessable_entity)
      |> json(%{error: "No active campaign selected"})
    end
  end

  # POST /api/v2/encounters/:id/apply_combat_action
  # Processes combat actions including boost, up check, and batched combat updates
  def apply_combat_action(conn, %{"encounter_id" => fight_id} = params) do
    current_user = Guardian.Plug.current_resource(conn)

    if current_user.current_campaign_id do
      case get_fight(fight_id, current_user.current_campaign_id) do
        {:ok, fight} ->
          if authorize_campaign_modification(fight.campaign_id, current_user) do
            try do
              # Handle different action types
              result =
                case params["action_type"] do
                  "boost" ->
                    Logger.info("💪 BOOST ACTION: Processing boost for fight #{fight.id}")

                    case BoostService.apply_boost(fight, params, broadcast: false) do
                      {:ok, updated_fight} ->
                        updated_fight

                      {:error, reason} ->
                        Logger.error("Boost action failed: #{inspect(reason)}")
                        raise "Boost action failed: #{inspect(reason)}"
                    end

                  "up_check" ->
                    Logger.info("🎲 UP CHECK ACTION: Processing Up Check for fight #{fight.id}")

                    case UpCheckService.apply_up_check(fight, params, broadcast: false) do
                      {:ok, updated_fight} ->
                        updated_fight

                      {:error, reason} ->
                        Logger.error("Up check failed: #{inspect(reason)}")
                        raise "Up check failed: #{inspect(reason)}"
                    end

                  _ ->
                    character_updates = params["character_updates"] || []

                    Logger.info(
                      "🔄 BATCHED COMBAT: Applying #{length(character_updates)} character updates to fight #{fight.id}"
                    )

                    case CombatActionService.apply_combat_action(fight, character_updates,
                           broadcast: false
                         ) do
                      {:ok, updated_fight} ->
                        Logger.info("✅ Combat action applied successfully")
                        updated_fight

                      {:error, reason} ->
                        Logger.error("❌ Combat action failed: #{inspect(reason)}")
                        raise "Combat action failed: #{inspect(reason)}"
                    end
                end

              # Return updated encounter with all associations
              fight_with_associations = preload_encounter_associations(result)

              # Broadcast encounter update to all connected clients
              CampaignChannel.broadcast_encounter_update(
                result.campaign_id,
                fight_with_associations
              )

              # Update Discord fight message if connected
              Notifications.maybe_notify_discord(result)

              conn
              |> put_view(ShotElixirWeb.Api.V2.EncounterView)
              |> render("show.json", encounter: fight_with_associations)
            rescue
              error ->
                Logger.error("Error applying combat action: #{inspect(error)}")

                conn
                |> put_status(:internal_server_error)
                |> json(%{error: "Failed to apply combat action"})
            end
          else
            conn
            |> put_status(:forbidden)
            |> json(%{error: "Access denied"})
          end

        {:error, :not_found} ->
          conn
          |> put_status(:not_found)
          |> json(%{error: "Encounter not found"})
      end
    else
      conn
      |> put_status(:unprocessable_entity)
      |> json(%{error: "No active campaign selected"})
    end
  end

  # POST /api/v2/encounters/:id/apply_chase_action
  # Handles vehicle chase actions
  def apply_chase_action(conn, %{"encounter_id" => fight_id} = params) do
    current_user = Guardian.Plug.current_resource(conn)

    if current_user.current_campaign_id do
      case get_fight(fight_id, current_user.current_campaign_id) do
        {:ok, fight} ->
          if authorize_campaign_modification(fight.campaign_id, current_user) do
            try do
              vehicle_updates = params["vehicle_updates"] || []

              Logger.info(
                "🏎️ CHASE ACTION: Applying #{length(vehicle_updates)} vehicle updates to fight #{fight.id}"
              )

              result =
                case ChaseActionService.apply_chase_action(fight, vehicle_updates,
                       broadcast: false
                     ) do
                  {:ok, updated_fight} ->
                    updated_fight

                  {:error, reason} ->
                    Logger.error("Chase action failed: #{inspect(reason)}")
                    raise "Chase action failed: #{inspect(reason)}"
                end

              # Return updated encounter with all associations
              fight_with_associations = preload_encounter_associations(result)

              # Broadcast encounter update to all connected clients
              CampaignChannel.broadcast_encounter_update(
                result.campaign_id,
                fight_with_associations
              )

              # Update Discord fight message if connected
              Notifications.maybe_notify_discord(result)

              conn
              |> put_view(ShotElixirWeb.Api.V2.EncounterView)
              |> render("show.json", encounter: fight_with_associations)
            rescue
              error ->
                Logger.error("Error applying chase action: #{inspect(error)}")

                conn
                |> put_status(:internal_server_error)
                |> json(%{error: "Failed to apply chase action"})
            end
          else
            conn
            |> put_status(:forbidden)
            |> json(%{error: "Access denied"})
          end

        {:error, :not_found} ->
          conn
          |> put_status(:not_found)
          |> json(%{error: "Encounter not found"})
      end
    else
      conn
      |> put_status(:unprocessable_entity)
      |> json(%{error: "No active campaign selected"})
    end
  end

  # Private helper functions
  defp preload_encounter_associations(fight) do
    ShotElixir.Repo.preload(
      fight,
      [
        :effects,
        :chase_relationships,
        shots: [
          :character_effects,
          :location_ref,
          character: [:faction, :character_schticks, :carries, :user],
          vehicle: [:faction]
        ]
      ],
      force: true
    )
  end

  defp authorize_campaign_access(campaign, user) do
    campaign.user_id == user.id || user.admin ||
      Campaigns.is_member?(campaign.id, user.id)
  end

  defp authorize_campaign_modification(campaign_id, user) do
    case Campaigns.get_campaign_basic(campaign_id) do
      nil ->
        false

      campaign ->
        # Allow campaign owners, admins, and all campaign members
        # This enables players using magic links to apply combat actions
        campaign.user_id == user.id || user.admin ||
          Campaigns.is_member?(campaign.id, user.id)
    end
  end

  defp get_fight(fight_id, campaign_id) do
    case Fights.get_fight(fight_id) do
      nil ->
        {:error, :not_found}

      fight ->
        if fight.campaign_id == campaign_id do
          {:ok, fight}
        else
          {:error, :not_found}
        end
    end
  end

  defp translate_errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
  end
end
