// c6m3_port_rework.nut -- 12v12 rework of the c6m3_port map/director script.
//
// This custom-named script is loaded explicitly by modifying the map entity
// relay_begin_director_script:
//     OnTrigger: @director,BeginScript,c6m3_port_rework,0,-1
// (stock map calls BeginScript c6m3_port, whose .nuc lives in the DLC VPK).
//
// Purpose: HUD denominator and DirectorOptions for the 12v12 finale.
// Once the finale starts, LocalScript.GasCanTouched/GasCanPoured resolve
// through MapScript to the functions in c6m3_port_finale.nut (loaded by the
// engine's default <map>_finale rule, same as c1m4_atrium_finale.nut).
//
// This file is intentionally ASCII-only.
// 12v12 supply = 16 native gascans + 18 applemod_gascan_extra_01..18 = 34.
// Requirement = 32 pours, leaving 2 spare cans.

Msg( " c6m3_port map script (applemod12v12 rework) \n" );

// HUD denominator: game_scavenge_progress_display on progress_display.
// 32 = 34 available - 2 slack.
NumCansNeeded <- 32;

DirectorOptions <-
{
	CommonLimit = 30
}

NavMesh.UnblockRescueVehicleNav()

// Set HUD total immediately when the map/round script starts.
// c6m3_port_finale.nut also re-applies this when the finale script loads,
// because a stale stock map script can overwrite the goal back to 16.
EntFire( "progress_display", "SetTotalItems", NumCansNeeded );
Msg( " 12v12 c6m3_port_rework: progress_display total -> 32 \n" );
