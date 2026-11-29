/**
 * Serverblight: a rare stalker event for TF2 servers (any map with a nav mesh).
 *
 * Every Serverblight body is a tf_zombie (the spell-skeleton NextBot: no boss bar, no emerge show,
 * no scare stun) on the Halloween team, so it hunts RED and BLU alike. Right after it spawns its
 * model is swapped to a class model (Valve's original zombie code did the same), which has the
 * run/swing/flinch activities its body code uses, so it walks and swings as a mercenary.
 *
 * The main one is the amalgam: a class body with more bodies growing out of its spine, head, back
 * and hands, posed by death animations (dieviolent, death_headshot/backstab/burning, the laugh
 * taunt) at random frames: some frozen mid-fall, some writhing, all spasming now and then.
 * It screams with low-pitched class death screams and walks with the Horsemann's footfalls.
 *
 * Every kill spreads it: the victim's body is taken and a lesser copy in the victim's class
 * (tf2cc custom-class models included) rises where they died, with its own health and timer.
 *
 * Lead-up and hunt: lines from the Serverblight videos and real players' names and earlier chat
 * appear as player chat, fake joins/leaves, distant screams and footsteps from unseen spots.
 *
 * Killfeed: the TF2 death notice only prints names of real client slots, so while any body
 * exists a hidden fake client named SERVERBLIGHT is kept (join/leave lines muted) and kills
 * are re-credited to it in player_death.
 *
 * Every part has a cvar (sm_serverblight_*). Admin commands: sm_serverblight_spawn (sm_sbspawn),
 * sm_serverblight_kill (sm_sbkill), sm_serverblight_status, sm_serverblightfuckoff /
 * sm_iamtestingshitfuckoff / sm_serverblightfuckon (persistent kill switch).
 */
#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#undef REQUIRE_EXTENSIONS
#include <ripext>
#define REQUIRE_EXTENSIONS
// hook for an optional server-side screen of replayed chat lines and names; this build allows everything
bool SB_IsBlocked(const char[] text)
{
	#pragma unused text
	return false;
}

#pragma semicolon 1
#pragma newdecls required
#pragma dynamic 2621440   // 10 MB heap: .nav files are read whole into memory

#define PLUGIN_VERSION "1.6.0"

#define MAX_CRUMBS   2500
#define MAX_PARTS    12
#define MAX_BLIGHT   16
#define MAX_LINES    96
#define MAX_ECHO     48
#define MAX_TAKEN    16
#define MAX_RECENT   24
#define MAX_ROOMS    32
#define MAX_HURTS    96

public Plugin myinfo =
{
	name = "Serverblight",
	author = "AgitationSkeleton",
	description = "Rare amalgam stalker event",
	version = PLUGIN_VERSION,
	url = ""
};

// ---------------------------------------------------------------- cvars
ConVar g_cvEnabled, g_cvMaps, g_cvRandom, g_cvInterval, g_cvChance, g_cvChanceByHumans, g_cvCooldown, g_cvMinHumans;
ConVar g_cvLeadup, g_cvLeadupSteps, g_cvLeadupTime, g_cvChat, g_cvEcho, g_cvFakeJoin, g_cvLureSounds, g_cvCenter;
ConVar g_cvHuntBeats, g_cvHuntBeatMin, g_cvHuntBeatMax;
ConVar g_cvRealNames, g_cvImpersonatePresent, g_cvRecentWindow;
ConVar g_cvHealth, g_cvDamage, g_cvScale, g_cvHeadScale, g_cvLifetime, g_cvMaxLinger;
ConVar g_cvAmalgam, g_cvFused, g_cvFrozenShare, g_cvTwitch, g_cvUndeadSkins;
ConVar g_cvBallRadius, g_cvBallRoll, g_cvBallTumble, g_cvBeatNearDist, g_cvBeatNearMin;
ConVar g_cvCopies, g_cvCopyMax, g_cvCopyChain, g_cvCopyHealth, g_cvCopyDamage, g_cvCopyLifetime, g_cvCopyScale, g_cvCopyDelay;
ConVar g_cvScreams, g_cvScreamMin, g_cvScreamMax, g_cvScreamPitchMin, g_cvScreamPitchMax, g_cvScreamLayers, g_cvScreamLevel;
ConVar g_cvMuteSkeleton, g_cvNoGibs, g_cvFootsteps, g_cvFootstepStride, g_cvFootstepLevel;
ConVar g_cvKillfeed, g_cvKillfeedName, g_cvKillIcon, g_cvTakeBodies, g_cvAssimilate;
ConVar g_cvResist, g_cvWeakMelee, g_cvWeakFire, g_cvWeakCrit, g_cvBurstDamage, g_cvBurstWindow, g_cvWeakCue;
ConVar g_cvSpawnMinDist, g_cvSpawnHidden, g_cvAvoidSpawnRooms, g_cvStuckRelocate, g_cvDeathScream;
ConVar g_cvTf2cc, g_cvTf2ccBodies, g_cvTf2ccScreamShare;
ConVar g_cvDebug;
ConVar g_cvAllowBots, g_cvRequireNav, g_cvSpawnPool, g_cvObserver, g_cvAvoidHurt;
ConVar g_cvZeroQuota, g_cvEndOnDeath, g_cvEndOnLoneKill, g_cvEndDelay;
ConVar g_cvLevelWindow;
ConVar g_cvChatFlesh, g_cvChatFleshVolume, g_cvKillThanks, g_cvThanksPitchMin, g_cvThanksPitchMax;
ConVar g_cvEndOnEscape, g_cvEscapeWindow;
ConVar g_cvContort;
ConVar g_cvBlockSuicide, g_cvBlockTeam, g_cvBlockClass;
ConVar g_cvEndOnRoundWin, g_cvObjClones;
int g_objClones;   // clones spawned for objective progress during this event
ConVar g_cvHallu, g_cvHalluChance, g_cvHalluMax, g_cvHalluTurn, g_cvHalluBecomeMain, g_cvHalluWalk, g_cvHalluCalls;

// hallucinations: fake players standing or walking where a human can see them
#define MAX_HALLU 6
enum struct Hallu
{
	int ref;
	int id;            // model id (1..9 class, 100/101 tf2cc) for voice and pose layout
	int skin;
	bool walking;
	float dir[3];
	float expire;
	float nextCall;
	char model[PLATFORM_MAX_PATH];
}
Hallu g_h[MAX_HALLU];
int g_halluTick;
float g_escapedAt[MAXPLAYERS + 1];   // when each player last died to a death trigger
float g_levelMin, g_levelMax, g_levelWindow;   // player-spawn height range and the allowed band around it
bool g_levelKnown;
ConVar g_cvDiscord, g_cvDiscordConfig, g_cvDiscordBeats, g_cvDiscordName, g_cvDiscordRelayCopies;

// ---------------------------------------------------------------- bodies
enum struct Blight
{
	int ref;
	bool main;
	bool dying;
	float spawnedAt;
	float despawnAt;
	float nextScream;
	float stride;
	float lastPos[3];
	float outside[3];   // last position outside every spawn room
	float anchor[3];    // stuck watchdog: where it was when it last made progress
	float anchorTime;
}
Blight g_b[MAX_BLIGHT];

int g_hub = INVALID_ENT_REFERENCE;   // invisible prop the mass is built on; rotated every tick
float g_rollAngle, g_tumble, g_hubLast[3];
float g_ballRadius;
int g_parts[MAX_PARTS];          // the main body's fused bodies
float g_partRate[MAX_PARTS];
float g_partScale[MAX_PARTS];
int g_partCount;
int g_thinkTick;
Handle g_thinkTimer;
float g_nextHuntBeat;
bool g_blockBreak;               // suppress the skeleton's BreakModel (gibs) while we remove a body

int g_fake;                      // fake client index for the killfeed, 0 if none
bool g_creatingFake;
float g_lastEvent = -99999.0;
bool g_leadupActive;
bool g_eventActive;          // from the lead-up (or the appearance) until every body is gone
bool g_eventAppeared;        // the main body came out during this event
int g_savedQuota = -1;       // tf_bot_quota before the event, -1 = untouched
Handle g_endTimer;
bool g_leadupRandom;   // the running lead-up came from a random roll (abandoned if bots join)
int g_leadupStep, g_leadupSteps;
Handle g_leadupTimer;
float g_lastMonsterHit[MAXPLAYERS + 1];
float g_burstTimes[64];
float g_burstAmts[64];
int g_burstNext;
float g_lastCue;
char g_mapName[64];

float g_crumbs[MAX_CRUMBS][3];
bool g_crumbSeed[MAX_CRUMBS];    // a map-entity seed, not a spot a player stood on (less sure to be walkable)
int g_crumbCount;
int g_navAreas;
int g_navExcluded;               // areas left out for being in a spawn room or death barrier                  // spots loaded from the map's .nav (NextBot-walkable area centres)
#define MAX_NAV 6000
int g_crumbNav[MAX_CRUMBS];      // nav area index of a spot, -1 if it isn't one
float g_navCenter[MAX_NAV][3];
int g_navRoot[MAX_NAV];          // connected-component root of each area
int g_navTotal;
float g_roomMin[MAX_ROOMS][3], g_roomMax[MAX_ROOMS][3];
int g_roomCount;
float g_hurtMin[MAX_HURTS][3], g_hurtMax[MAX_HURTS][3];   // trigger_hurt volumes: canonically it cannot enter death barriers
int g_hurtCount;

char g_lines[MAX_LINES][192];
int g_lineCount;

char g_echoName[MAX_ECHO][MAX_NAME_LENGTH];
char g_echoText[MAX_ECHO][128];
int g_echoTeam[MAX_ECHO];
int g_echoCount, g_echoNext;

char g_taken[MAX_TAKEN][MAX_NAME_LENGTH];
int g_takenTeam[MAX_TAKEN];
int g_takenCount;

char g_recentName[MAX_RECENT][MAX_NAME_LENGTH];
int g_recentTeam[MAX_RECENT];
float g_recentTime[MAX_RECENT];   // GetEngineTime: survives map changes
int g_recentNext;

// model ids: 1..9 = TFClassType (scout, sniper, soldier, demo, medic, heavy, pyro, spy, engineer); 100/101 = tf2cc
static const char g_classModels[10][] =
{
	"", "models/player/scout.mdl", "models/player/sniper.mdl", "models/player/soldier.mdl",
	"models/player/demo.mdl", "models/player/medic.mdl", "models/player/heavy.mdl",
	"models/player/pyro.mdl", "models/player/spy.mdl", "models/player/engineer.mdl"
};
static const char g_ccModels[][] = { "models/player/tf2cc/mercenary.mdl", "models/player/tf2cc/civilian.mdl" };

static const char g_screams[][] =
{
	"vo/scout_paincrticialdeath01.mp3", "vo/scout_paincrticialdeath02.mp3", "vo/scout_paincrticialdeath03.mp3",
	"vo/soldier_paincrticialdeath01.mp3", "vo/soldier_paincrticialdeath02.mp3", "vo/soldier_paincrticialdeath03.mp3",
	"vo/pyro_paincrticialdeath01.mp3", "vo/pyro_paincrticialdeath02.mp3", "vo/pyro_paincrticialdeath03.mp3",
	"vo/demoman_paincrticialdeath01.mp3", "vo/demoman_paincrticialdeath02.mp3", "vo/demoman_paincrticialdeath03.mp3",
	"vo/heavy_paincrticialdeath01.mp3", "vo/heavy_paincrticialdeath02.mp3", "vo/heavy_paincrticialdeath03.mp3",
	"vo/engineer_paincrticialdeath01.mp3", "vo/engineer_paincrticialdeath02.mp3", "vo/engineer_paincrticialdeath03.mp3",
	"vo/medic_paincrticialdeath01.mp3", "vo/medic_paincrticialdeath02.mp3", "vo/medic_paincrticialdeath03.mp3",
	"vo/sniper_paincrticialdeath01.mp3", "vo/sniper_paincrticialdeath02.mp3", "vo/sniper_paincrticialdeath03.mp3",
	"ambient/halloween/male_scream_03.wav", "ambient/halloween/male_scream_05.wav", "ambient/halloween/male_scream_08.wav",
	"ambient/halloween/male_scream_11.wav", "ambient/halloween/male_scream_14.wav", "ambient/halloween/male_scream_17.wav"
};
static const char g_ccScreams[][] =
{
	"vo/custom/mercenary_paincrticialdeath01.wav", "vo/custom/mercenary_paincrticialdeath02.wav",
	"vo/custom/mercenary_paincrticialdeath03.wav", "vo/custom/mercenary_paincrticialdeath04.wav",
	"vo/custom/mercenary_painsevere01.wav", "vo/custom/mercenary_painsevere04.wav",
	"vo/custom/civilian_paincriticaldeath01.wav", "vo/custom/civilian_paincriticaldeath02.wav",
	"vo/custom/civilian_paincriticaldeath03.wav", "vo/custom/civilian_paincriticaldeath04.wav",
	"vo/custom/civilian_paincriticaldeath05.wav", "vo/custom/civilian_paincriticaldeath06.wav",
	"vo/custom/civilian_paincriticaldeath07.wav", "vo/custom/civilian_painsevere01.wav"
};
// distant lures ("come over here"): help-me calls and evil laughs, pitched down
static const char g_lures[][] =
{
	"vo/medic_helpme01.mp3", "vo/medic_helpme02.mp3", "vo/heavy_helpme01.mp3", "vo/heavy_helpme02.mp3",
	"vo/engineer_helpme01.mp3", "vo/demoman_helpme01.mp3", "vo/medic_laughevil01.mp3", "vo/heavy_laughevil01.mp3"
};
// a wet impact with every line of its chat (HL2 base content, mounted by TF2)
static const char g_flesh[][] =
{
	"physics/flesh/flesh_impact_bullet1.wav", "physics/flesh/flesh_impact_bullet2.wav", "physics/flesh/flesh_impact_bullet3.wav",
	"physics/flesh/flesh_impact_bullet4.wav", "physics/flesh/flesh_impact_bullet5.wav",
	"physics/flesh/flesh_impact_hard1.wav", "physics/flesh/flesh_impact_hard2.wav", "physics/flesh/flesh_impact_hard3.wav",
	"physics/flesh/flesh_impact_hard4.wav", "physics/flesh/flesh_impact_hard5.wav", "physics/flesh/flesh_impact_hard6.wav",
	"physics/flesh/flesh_squishy_impact_hard1.wav", "physics/flesh/flesh_squishy_impact_hard2.wav",
	"physics/flesh/flesh_squishy_impact_hard3.wav", "physics/flesh/flesh_squishy_impact_hard4.wav",
	"physics/flesh/flesh_bloody_impact_hard1.wav"
};
// what it says after a kill
static const char g_thanks[][] =
{
	"vo/scout_thanks01.mp3", "vo/scout_thanks02.mp3", "vo/soldier_thanks01.mp3", "vo/soldier_thanks02.mp3",
	"vo/pyro_thanks01.mp3", "vo/demoman_thanks01.mp3", "vo/demoman_thanks02.mp3", "vo/heavy_thanks01.mp3",
	"vo/heavy_thanks02.mp3", "vo/heavy_thanks03.mp3", "vo/engineer_thanks01.mp3", "vo/medic_thanks01.mp3",
	"vo/medic_thanks02.mp3", "vo/sniper_thanks01.mp3", "vo/sniper_thanks02.mp3", "vo/spy_thanks01.mp3",
	"vo/spy_thanks02.mp3", "vo/spy_thanks03.mp3"
};
static const char g_ccThanks[][] =
{
	"vo/custom/mercenary_thanks01.wav", "vo/custom/mercenary_thanks02.wav", "vo/custom/civilian_thanks01.wav",
	"vo/custom/civilian_thanks02.wav", "vo/custom/civilian_thanks03.wav", "vo/custom/civilian_thanks04.wav"
};

static const char g_footsteps[][] = { "player/footsteps/giant1.wav", "player/footsteps/giant2.wav" };

bool g_ccLoaded;       // tf2cc library present
bool g_ccPrecached;

static const char g_defaultLines[][] =
{
	// The Empty Server
	"chat|dicksalot|red|where yall at",
	"chat|dicksalot|red|idle server bs",
	"chat|dicksalot|red|why cant i disconnect",
	"chat|dicksalot|red|why cant i disconnect",
	"leave|Breadolphin|Disconnect by user.",
	"chat|Hector0n|blue|come over here",
	"sound|lure||",
	"center|||DON'T LET IT TAKE YOU ALIVE",
	"chat|GUILLIESUIT|blue|I like this new weapon.",
	// Migration
	"chat|GUILLIESUIT|deadblue|I'm having so much fun!",
	"chat|GUILLIESUIT|deadblue|I'm having so much fun!",
	"join|JonyDany12||",
	"chat|JonyDany12|red|hello?",
	// SERVERBLIGHT
	"chat|scubamaster96|red|we go together",
	"chat|scubamaster96|deadred|we go together",
	"join|Directionz||",
	"sound|steps||",
	"sound|scream||",
	"echo|||"
};

// ---------------------------------------------------------------- setup
public void OnPluginStart()
{
	CreateConVar("sm_serverblight_version", PLUGIN_VERSION, "Serverblight version", FCVAR_NOTIFY | FCVAR_DONTRECORD);
	g_cvEnabled      = CreateConVar("sm_serverblight_enabled", "1", "Master switch. 0 removes every body and stops everything.", _, true, 0.0, true, 1.0);
	g_cvMaps         = CreateConVar("sm_serverblight_maps", "", "Comma-separated maps it may appear on (random and manual). Empty = any map.");
	g_cvRandom       = CreateConVar("sm_serverblight_random", "1", "Random appearances. 0 = only the admin spawn command.", _, true, 0.0, true, 1.0);
	g_cvInterval     = CreateConVar("sm_serverblight_check_interval", "60", "Seconds between random rolls.", _, true, 10.0);
	g_cvChance       = CreateConVar("sm_serverblight_chance", "0.006", "Base chance per roll, scaled by sm_serverblight_chance_by_humans (0.006 every 60s with one player = about once per 2.8 hours of solo play).", _, true, 0.0, true, 1.0);
	g_cvChanceByHumans = CreateConVar("sm_serverblight_chance_by_humans", "1.0,0.2,0.05,0.015,0.005", "Comma list: chance multiplier for 1,2,3... human players; the last value covers anything higher. Lone players are its prey; busy servers almost never see it.");
	g_cvCooldown     = CreateConVar("sm_serverblight_cooldown", "7200", "Minimum seconds between random events (half of it also applies at map start).", _, true, 0.0);
	g_cvAllowBots    = CreateConVar("sm_serverblight_allow_bots", "1", "Allow random events while bots are in the game. 0 = no random event (and a random lead-up is abandoned) while any bot is on.", _, true, 0.0, true, 1.0);
	g_cvZeroQuota    = CreateConVar("sm_serverblight_zero_bot_quota", "0", "During an event, set tf_bot_quota to 0 (bots leave) and restore the previous value when the event ends.", _, true, 0.0, true, 1.0);
	g_cvEndOnDeath   = CreateConVar("sm_serverblight_end_on_death", "1", "When the main body is destroyed, end the whole event (copies vanish) after sm_serverblight_end_delay.", _, true, 0.0, true, 1.0);
	g_cvEndOnLoneKill = CreateConVar("sm_serverblight_end_on_lone_kill", "1", "When it kills the only human player on the server, it despawns and ends the event after sm_serverblight_end_delay.", _, true, 0.0, true, 1.0);
	g_cvEndDelay     = CreateConVar("sm_serverblight_end_delay", "3", "Seconds before an event ends after the main body dies or it takes the last human.", _, true, 0.0, true, 60.0);
	g_cvRequireNav   = CreateConVar("sm_serverblight_require_nav", "1", "No random event on maps without a nav mesh (its NextBots cannot move there).", _, true, 0.0, true, 1.0);
	g_cvMinHumans    = CreateConVar("sm_serverblight_min_humans", "1", "Human players needed for a random event.", _, true, 0.0);

	g_cvLeadup       = CreateConVar("sm_serverblight_leadup", "1", "Paranoia lead-up before a random appearance.", _, true, 0.0, true, 1.0);
	g_cvLeadupSteps  = CreateConVar("sm_serverblight_leadup_steps", "4", "Lead-up beats before it appears.", _, true, 1.0, true, 20.0);
	g_cvLeadupTime   = CreateConVar("sm_serverblight_leadup_time", "100", "Seconds the lead-up is spread over.", _, true, 5.0);
	g_cvHuntBeats    = CreateConVar("sm_serverblight_hunt_beats", "1", "Keep the paranoia beats (chat, echoes, fake joins/leaves, distant sounds) going while it hunts.", _, true, 0.0, true, 1.0);
	g_cvHuntBeatMin  = CreateConVar("sm_serverblight_hunt_beat_min", "30", "Seconds between beats while it hunts far from everyone (lower bound).", _, true, 1.0);
	g_cvHuntBeatMax  = CreateConVar("sm_serverblight_hunt_beat_max", "50", "Seconds between beats while it hunts far from everyone (upper bound).", _, true, 1.0);
	g_cvBeatNearDist = CreateConVar("sm_serverblight_beat_near_dist", "2000", "Beats speed up as a body gets closer than this to a human player.", _, true, 100.0);
	g_cvBeatNearMin  = CreateConVar("sm_serverblight_beat_near_min", "7", "Seconds between beats when a body is right next to a human player.", _, true, 1.0);
	g_cvChat         = CreateConVar("sm_serverblight_chat", "1", "Fake player chat lines.", _, true, 0.0, true, 1.0);
	g_cvEcho         = CreateConVar("sm_serverblight_echo", "1", "Replay real players' earlier public chat (under *DEAD* for gone/taken players).", _, true, 0.0, true, 1.0);
	g_cvFakeJoin     = CreateConVar("sm_serverblight_fakejoin", "1", "Fake 'joined the game' / 'left the game' lines.", _, true, 0.0, true, 1.0);
	g_cvLureSounds   = CreateConVar("sm_serverblight_lure_sounds", "1", "Distant screams, footsteps and help-me calls from unseen spots.", _, true, 0.0, true, 1.0);
	g_cvCenter       = CreateConVar("sm_serverblight_center_text", "1", "Allow center-screen lines (DON'T LET IT TAKE YOU ALIVE).", _, true, 0.0, true, 1.0);
	g_cvRealNames    = CreateConVar("sm_serverblight_real_names", "0.5", "Chance a chat/join/leave beat uses a real player's name (present, recently joined, or recently left) instead of a lore name.", _, true, 0.0, true, 1.0);
	g_cvImpersonatePresent = CreateConVar("sm_serverblight_impersonate_present", "1", "Allow names of players currently on the server.", _, true, 0.0, true, 1.0);
	g_cvRecentWindow = CreateConVar("sm_serverblight_recent_window", "3600", "Seconds a player who joined or left stays a candidate name.", _, true, 0.0);

	g_cvHealth       = CreateConVar("sm_serverblight_health", "2500", "Main body health.", _, true, 1.0);
	g_cvDamage       = CreateConVar("sm_serverblight_damage", "45", "Main body damage per hit (the skeleton's own is 30). 0 = unchanged.", _, true, 0.0);
	g_cvScale        = CreateConVar("sm_serverblight_scale", "1.2", "Main body model scale.", _, true, 0.3, true, 3.0);
	g_cvHeadScale    = CreateConVar("sm_serverblight_head_scale", "1.0", "Head scale of every body. 1 = normal.", _, true, 0.2, true, 4.0);
	g_cvLifetime     = CreateConVar("sm_serverblight_lifetime", "600", "Seconds the main body hunts before it tries to leave (it leaves once nobody can see it).", _, true, 10.0);
	g_cvMaxLinger    = CreateConVar("sm_serverblight_max_linger", "45", "Extra seconds a body waits to be unseen before it is removed anyway.", _, true, 0.0);

	g_cvAmalgam      = CreateConVar("sm_serverblight_amalgam", "1", "Main body is a rolling mass of fused bodies (on an invisible skeleton). 0 = a plain visible skeleton.", _, true, 0.0, true, 1.0);
	g_cvFused        = CreateConVar("sm_serverblight_amalgam_fused", "9", "Bodies in the mass, posed by death animations.", _, true, 1.0, true, 11.0);
	g_cvBallRadius   = CreateConVar("sm_serverblight_amalgam_radius", "34", "Radius of the mass's core in units (before sm_serverblight_scale); bodies sink their feet into it and sprawl outward.", _, true, 8.0, true, 120.0);
	g_cvBallRoll     = CreateConVar("sm_serverblight_amalgam_roll", "1.0", "How much the mass rolls per distance walked (1 = rolls like a ball of its size, 0 = no rolling).", _, true, 0.0, true, 5.0);
	g_cvBallTumble   = CreateConVar("sm_serverblight_amalgam_tumble", "25", "Degrees per second the mass churns and tumbles even when standing still.", _, true, 0.0, true, 360.0);
	g_cvFrozenShare  = CreateConVar("sm_serverblight_amalgam_frozen", "0.35", "Share of fused bodies frozen mid-death; the rest writhe in a slow loop.", _, true, 0.0, true, 1.0);
	g_cvTwitch       = CreateConVar("sm_serverblight_amalgam_twitch", "1", "Fused bodies spasm to other frames now and then.", _, true, 0.0, true, 1.0);
	g_cvUndeadSkins  = CreateConVar("sm_serverblight_undead_skins", "1", "Allow the undead (Voodoo-Cursed) skins on stock-class bodies.", _, true, 0.0, true, 1.0);

	g_cvCopies       = CreateConVar("sm_serverblight_copies", "1", "Each kill spreads it: a lesser copy in the victim's class rises where they died.", _, true, 0.0, true, 1.0);
	g_cvCopyMax      = CreateConVar("sm_serverblight_copy_max", "6", "Most copies alive at once.", _, true, 0.0, true, 15.0);
	g_cvCopyChain    = CreateConVar("sm_serverblight_copy_chain", "1", "Copies' kills spread copies too.", _, true, 0.0, true, 1.0);
	g_cvCopyHealth   = CreateConVar("sm_serverblight_copy_health", "450", "Copy health.", _, true, 1.0);
	g_cvCopyDamage   = CreateConVar("sm_serverblight_copy_damage", "30", "Copy damage per hit. 0 = unchanged (30).", _, true, 0.0);
	g_cvCopyLifetime = CreateConVar("sm_serverblight_copy_lifetime", "180", "Seconds a copy hunts before it tries to leave.", _, true, 5.0);
	g_cvCopyScale    = CreateConVar("sm_serverblight_copy_scale", "1.0", "Copy model scale.", _, true, 0.3, true, 3.0);
	g_cvCopyDelay    = CreateConVar("sm_serverblight_copy_delay", "1.5", "Seconds after the kill before the copy rises.", _, true, 0.0, true, 10.0);

	g_cvScreams      = CreateConVar("sm_serverblight_screams", "1", "Scream while hunting.", _, true, 0.0, true, 1.0);
	g_cvScreamMin    = CreateConVar("sm_serverblight_scream_min", "4", "Minimum seconds between screams (copies scream half as often).", _, true, 0.5);
	g_cvScreamMax    = CreateConVar("sm_serverblight_scream_max", "10", "Maximum seconds between screams.", _, true, 0.5);
	g_cvScreamPitchMin = CreateConVar("sm_serverblight_scream_pitch_min", "55", "Lowest scream pitch (100 = normal).", _, true, 10.0, true, 255.0);
	g_cvScreamPitchMax = CreateConVar("sm_serverblight_scream_pitch_max", "85", "Highest scream pitch.", _, true, 10.0, true, 255.0);
	g_cvScreamLayers = CreateConVar("sm_serverblight_scream_layers", "2", "Screams played at once by the main body (a chorus of victims).", _, true, 1.0, true, 4.0);
	g_cvScreamLevel  = CreateConVar("sm_serverblight_scream_level", "100", "Scream sound level in dB.", _, true, 60.0, true, 150.0);

	g_cvMuteSkeleton = CreateConVar("sm_serverblight_mute_skeleton", "1", "Block the skeleton's own laughs and bone sounds.", _, true, 0.0, true, 1.0);
	g_cvNoGibs       = CreateConVar("sm_serverblight_no_gibs", "1", "Block the skeleton gibs a tf_zombie throws when it is removed.", _, true, 0.0, true, 1.0);
	g_cvFootsteps    = CreateConVar("sm_serverblight_footsteps", "1", "Horsemann giant footfalls while the main body walks.", _, true, 0.0, true, 1.0);
	g_cvFootstepStride = CreateConVar("sm_serverblight_footstep_stride", "80", "Units walked per footfall.", _, true, 16.0);
	g_cvFootstepLevel = CreateConVar("sm_serverblight_footstep_level", "95", "Footfall level in dB (the Horsemann's own is 150, map-wide).", _, true, 60.0, true, 150.0);

	g_cvKillfeed     = CreateConVar("sm_serverblight_killfeed", "1", "Credit its kills to a hidden fake client so the killfeed reads its name.", _, true, 0.0, true, 1.0);
	g_cvKillfeedName = CreateConVar("sm_serverblight_killfeed_name", "SERVERBLIGHT", "Killer name shown in the killfeed.");
	g_cvKillIcon     = CreateConVar("sm_serverblight_killicon", "skull", "Killfeed icon (a name from scripts/mod_textures.txt: skull, skull_tf, purgatory, spellbook_skeleton...).");
	g_cvTakeBodies   = CreateConVar("sm_serverblight_take_bodies", "1", "Remove the ragdolls of players it kills.", _, true, 0.0, true, 1.0);
	g_cvAssimilate   = CreateConVar("sm_serverblight_assimilate", "1", "Remember its victims; later beats speak with their names and earlier chat.", _, true, 0.0, true, 1.0);

	g_cvResist       = CreateConVar("sm_serverblight_resist", "0.2", "Damage multiplier for ordinary hits on any body. 1 = no resistance.", _, true, 0.0, true, 10.0);
	g_cvWeakMelee    = CreateConVar("sm_serverblight_weak_melee", "1.5", "Damage multiplier for melee hits.", _, true, 0.0, true, 10.0);
	g_cvWeakFire     = CreateConVar("sm_serverblight_weak_fire", "1.0", "Damage multiplier for fire.", _, true, 0.0, true, 10.0);
	g_cvWeakCrit     = CreateConVar("sm_serverblight_weak_crit", "1.0", "Damage multiplier for critical hits.", _, true, 0.0, true, 10.0);
	g_cvBurstDamage  = CreateConVar("sm_serverblight_burst_damage", "900", "Excessive firepower: this much raw damage on one body within the burst window and every hit does full damage. 0 = off.", _, true, 0.0);
	g_cvBurstWindow  = CreateConVar("sm_serverblight_burst_window", "3.0", "Seconds for sm_serverblight_burst_damage.", _, true, 0.5);
	g_cvWeakCue      = CreateConVar("sm_serverblight_weak_cue", "1", "A body shrieks when hit by a weakness or overwhelmed.", _, true, 0.0, true, 1.0);

	g_cvSpawnMinDist = CreateConVar("sm_serverblight_spawn_min_dist", "900", "Preferred minimum distance from players for distant lure sounds and stuck relocation (the main body itself appears at the walkable spot farthest from every human).", _, true, 0.0);
	g_cvSpawnHidden  = CreateConVar("sm_serverblight_spawn_hidden", "1", "Only appear where no living player has line of sight.", _, true, 0.0, true, 1.0);
	g_cvAvoidSpawnRooms = CreateConVar("sm_serverblight_avoid_spawnrooms", "1", "Never appear inside func_respawnroom volumes, and push any body that walks into one back out.", _, true, 0.0, true, 1.0);
	g_cvStuckRelocate = CreateConVar("sm_serverblight_stuck_relocate", "1", "When a body's NextBot gets stuck, move it to a hidden spot instead of letting it die.", _, true, 0.0, true, 1.0);
	g_cvDeathScream  = CreateConVar("sm_serverblight_death_scream", "1", "Scream chorus when a body is killed or leaves while seen.", _, true, 0.0, true, 1.0);

	g_cvTf2cc        = CreateConVar("sm_serverblight_tf2cc", "1", "When the tf2cc custom-classes plugin is loaded, use Mercenary/Civilian bodies and screams.", _, true, 0.0, true, 1.0);
	g_cvTf2ccBodies  = CreateConVar("sm_serverblight_tf2cc_bodies", "1", "Fused bodies guaranteed to be a tf2cc class when tf2cc is on.", _, true, 0.0, true, 10.0);
	g_cvTf2ccScreamShare = CreateConVar("sm_serverblight_tf2cc_scream_share", "0.35", "Share of screams from the Mercenary/Civilian voice sets when tf2cc is on.", _, true, 0.0, true, 1.0);
	g_cvDebug        = CreateConVar("sm_serverblight_debug", "0", "Log decisions to the SourceMod log.", _, true, 0.0, true, 1.0);
	g_cvAvoidHurt    = CreateConVar("sm_serverblight_avoid_hurt", "1", "Never appear in, and push any body back out of, trigger_hurt volumes (death barriers, pits, kill floors).", _, true, 0.0, true, 1.0);
	g_cvLevelWindow  = CreateConVar("sm_serverblight_spawn_level_window", "0", "If above 0, spawn spots must lie within this many units above/below the map's player spawn heights (keeps it out of sealed-off levels far above or below). Per-map values in configs/serverblight_maps.cfg override this.", _, true, 0.0);
	g_cvChatFlesh    = CreateConVar("sm_serverblight_chat_flesh", "1", "Every line of its chat plays a random flesh impact for everyone.", _, true, 0.0, true, 1.0);
	g_cvChatFleshVolume = CreateConVar("sm_serverblight_chat_flesh_volume", "0.8", "Volume of the chat flesh impact.", _, true, 0.0, true, 1.0);
	g_cvKillThanks   = CreateConVar("sm_serverblight_kill_thanks", "1", "After a kill, the body that did it says a random class 'thanks' line.", _, true, 0.0, true, 1.0);
	g_cvThanksPitchMin = CreateConVar("sm_serverblight_thanks_pitch_min", "65", "Lowest pitch of the thanks line (100 = normal).", _, true, 10.0, true, 255.0);
	g_cvThanksPitchMax = CreateConVar("sm_serverblight_thanks_pitch_max", "85", "Highest pitch of the thanks line.", _, true, 10.0, true, 255.0);
	g_cvEndOnEscape  = CreateConVar("sm_serverblight_end_on_escape", "1", "End the event when every human player dies to a death trigger (trigger_hurt, point_hurt, a fatal fall) within sm_serverblight_escape_window: they escaped it the only way out.", _, true, 0.0, true, 1.0);
	g_cvEscapeWindow = CreateConVar("sm_serverblight_escape_window", "10", "Seconds within which every human must die to a death trigger for the event to end.", _, true, 1.0, true, 120.0);
	g_cvBlockSuicide = CreateConVar("sm_serverblight_block_suicide", "1", "While any body is out, human players cannot use kill or explode: they have to defeat it, jump into a death trigger, or outlast it.", _, true, 0.0, true, 1.0);
	g_cvBlockTeam    = CreateConVar("sm_serverblight_block_teamchange", "1", "While any body is out, human players cannot change team or go to spectator.", _, true, 0.0, true, 1.0);
	g_cvBlockClass   = CreateConVar("sm_serverblight_block_classchange", "1", "While any body is out, human players cannot change class.", _, true, 0.0, true, 1.0);
	g_cvEndOnRoundWin = CreateConVar("sm_serverblight_end_on_round_win", "1", "A team winning the round instantly defeats it (every body despawns, the event ends).", _, true, 0.0, true, 1.0);
	g_cvObjClones    = CreateConVar("sm_serverblight_objective_clones", "4", "Extra clones it raises as the round's objectives progress: progress (the higher of a team's flag captures out of tf_flag_caps_per_round, or the share of capture points a team owns) times this. 0 = off.", _, true, 0.0, true, 15.0);
	g_cvContort      = CreateConVar("sm_serverblight_contort", "1", "Distort its bodies at random: copies' heads balloon and shrink, the mass's bodies bulge in and out. (Per-bone elongation would need a custom model.)", _, true, 0.0, true, 1.0);
	g_cvHallu        = CreateConVar("sm_serverblight_hallucinations", "1", "Paranoia chat can come with a hallucination: a fake player standing or walking somewhere a human can see, in the team colour of the chat line.", _, true, 0.0, true, 1.0);
	g_cvHalluChance  = CreateConVar("sm_serverblight_hallucination_chance", "0.4", "Chance a paranoia chat line also shows a hallucination of its speaker.", _, true, 0.0, true, 1.0);
	g_cvHalluMax     = CreateConVar("sm_serverblight_hallucination_max", "2", "Most hallucinations at once.", _, true, 0.0, true, 6.0);
	g_cvHalluWalk    = CreateConVar("sm_serverblight_hallucination_walk", "0.6", "Share of hallucinations that walk (the rest stand idle).", _, true, 0.0, true, 1.0);
	g_cvHalluTurn    = CreateConVar("sm_serverblight_hallucination_turn", "0.35", "Chance an approached hallucination turns hostile instead of vanishing.", _, true, 0.0, true, 1.0);
	g_cvHalluBecomeMain = CreateConVar("sm_serverblight_hallucination_become_main", "0.4", "When one turns hostile during the lead-up, the chance it becomes the Serverblight itself (otherwise a hostile clone of its identity).", _, true, 0.0, true, 1.0);
	g_cvHalluCalls   = CreateConVar("sm_serverblight_hallucination_calls", "1", "Hallucinations call out 'help me' lines in their class voice at normal or lower pitch.", _, true, 0.0, true, 1.0);
	g_cvSpawnPool    = CreateConVar("sm_serverblight_spawn_pool", "6", "It appears at a random one of this many farthest unseen spots (1 = always the single farthest).", _, true, 1.0, true, 50.0);
	g_cvObserver     = CreateConVar("sm_serverblight_spectatable", "1", "Attach a chase camera (info_observer_point) to the main body so spectators can cycle to it.", _, true, 0.0, true, 1.0);
	g_cvDiscord      = CreateConVar("sm_serverblight_discord", "1", "Relay events (lead-up, appearance, kills, copies, death, leaving) to Discord. Needs the REST in Pawn extension.", _, true, 0.0, true, 1.0);
	g_cvDiscordConfig = CreateConVar("sm_serverblight_discord_config", "configs/sourcecord.cfg", "SourceMod-relative KeyValues file holding the webhook as Discord -> webhook_url (SourceCord's config). Read at map start; the URL is never printed or logged.");
	g_cvDiscordBeats = CreateConVar("sm_serverblight_discord_beats", "1", "Also relay the paranoia beats (fake chat, fake joins/leaves, center text) to Discord.", _, true, 0.0, true, 1.0);
	g_cvDiscordRelayCopies = CreateConVar("sm_serverblight_discord_copies", "1", "Also relay copies rising and being destroyed.", _, true, 0.0, true, 1.0);
	g_cvDiscordName  = CreateConVar("sm_serverblight_discord_name", "SERVERBLIGHT", "Webhook username for its Discord messages.");

	g_cvEnabled.AddChangeHook(OnEnabledChanged);
	AutoExecConfig(true, "serverblight");

	RegAdminCmd("sm_serverblight_spawn", Cmd_Spawn, ADMFLAG_SLAY, "sm_serverblight_spawn [now|leadup|copy] - spawn it at a random one of the farthest unseen spots (leadup: run the paranoia first; copy: a lesser copy)");
	RegAdminCmd("sm_sbspawn", Cmd_Spawn, ADMFLAG_SLAY, "Alias of sm_serverblight_spawn");
	RegAdminCmd("sm_serverblight_kill", Cmd_Kill, ADMFLAG_SLAY, "Remove every body and stop a lead-up");
	RegAdminCmd("sm_sbkill", Cmd_Kill, ADMFLAG_SLAY, "Alias of sm_serverblight_kill");
	RegAdminCmd("sm_serverblight_status", Cmd_Status, ADMFLAG_SLAY, "Serverblight state");
	RegAdminCmd("sm_serverblightfuckoff", Cmd_Off, ADMFLAG_SLAY, "Totally disable the Serverblight (persists across restarts)");
	RegAdminCmd("sm_iamtestingshitfuckoff", Cmd_Off, ADMFLAG_SLAY, "Alias of sm_serverblightfuckoff");
	RegAdminCmd("sm_serverblightfuckon", Cmd_On, ADMFLAG_SLAY, "Re-enable the Serverblight (persists across restarts)");
	RegAdminCmd("sm_serverblight_reloadlines", Cmd_ReloadLines, ADMFLAG_CONFIG, "Reload configs/serverblight_lines.txt");

	HookEvent("player_death", Ev_PlayerDeath, EventHookMode_Pre);
	HookEvent("teamplay_round_win", Ev_RoundWin);
	HookEvent("teamplay_flag_event", Ev_FlagEvent);
	HookEvent("teamplay_point_captured", Ev_PointCaptured);
	AddCommandListener(Cmd_Escape, "kill");
	AddCommandListener(Cmd_Escape, "explode");
	AddCommandListener(Cmd_Escape, "jointeam");
	AddCommandListener(Cmd_Escape, "spectate");
	AddCommandListener(Cmd_Escape, "autoteam");
	AddCommandListener(Cmd_Escape, "joinclass");
	AddCommandListener(Cmd_Escape, "join_class");
	HookEvent("player_connect_client", Ev_MuteFake, EventHookMode_Pre);
	HookEvent("player_connect", Ev_MuteFake, EventHookMode_Pre);
	HookEvent("player_disconnect", Ev_MuteFake, EventHookMode_Pre);
	HookEvent("player_team", Ev_MuteFakeTeam, EventHookMode_Pre);
	AddNormalSoundHook(OnSound);
	UserMsg um = GetUserMessageId("BreakModel");
	if (um != INVALID_MESSAGE_ID) HookUserMessage(um, UM_BreakModel, true);

	for (int i = 0; i < MAX_BLIGHT; i++) g_b[i].ref = INVALID_ENT_REFERENCE;
	for (int i = 0; i < MAX_HALLU; i++) g_h[i].ref = INVALID_ENT_REFERENCE;
	LoadLines();
	for (int i = 1; i <= MaxClients; i++)
		if (IsClientInGame(i))
			OnClientPutInServer(i);
}

public void OnAllPluginsLoaded()
{
	g_ccLoaded = LibraryExists("tf2cc");
}

public void OnLibraryAdded(const char[] name)
{
	if (StrEqual(name, "tf2cc")) g_ccLoaded = true;
}

public void OnLibraryRemoved(const char[] name)
{
	if (StrEqual(name, "tf2cc")) g_ccLoaded = false;
}

public void OnPluginEnd()
{
	RemoveAll(false);
	RemoveAllHallu();
	KickFake();
	RestoreQuota();
}

// ---------------------------------------------------------------- event state
void BeginEvent()
{
	if (g_eventActive) return;
	g_eventActive = true;
	g_objClones = 0;
	for (int c = 0; c <= MaxClients; c++) g_escapedAt[c] = 0.0;
	if (g_cvZeroQuota.BoolValue && g_savedQuota == -1)
	{
		ConVar q = FindConVar("tf_bot_quota");
		if (q != null && q.IntValue > 0)
		{
			g_savedQuota = q.IntValue;
			q.IntValue = 0;
			LogMessage("event: tf_bot_quota %d -> 0", g_savedQuota);
		}
	}
}

void RestoreQuota()
{
	if (g_savedQuota < 0) return;
	ConVar q = FindConVar("tf_bot_quota");
	if (q != null) q.IntValue = g_savedQuota;
	LogMessage("event over: tf_bot_quota restored to %d", g_savedQuota);
	g_savedQuota = -1;
}

// conclude the active event: every body gone, quota back, despawn notice if it was out
void EndEvent(const char[] why)
{
	delete g_endTimer;
	bool wasOut = CountBlights(false) > 0;
	bool hadMain = MainSlot() != -1;
	StopLeadup();
	RemoveAll(wasOut);
	RemoveAllHallu();
	RestoreQuota();
	// every event end is announced, with why, including ones that end before it ever appeared
	if (g_eventActive && (g_eventAppeared || hadMain)) DiscordHeader(":dash: **SERVERBLIGHT HAS DESPAWNED** (%s).", why);
	else if (g_eventActive) DiscordHeader(":dash: **SERVERBLIGHT EVENT ENDED** before it appeared (%s).", why);
	g_eventActive = false;
	g_eventAppeared = false;
	LogMessage("event ended: %s", why);
}

void ScheduleEnd(const char[] why)
{
	if (g_endTimer != null) return;
	DataPack dp;
	g_endTimer = CreateDataTimer(g_cvEndDelay.FloatValue, T_EndEvent, dp, TIMER_FLAG_NO_MAPCHANGE);
	dp.WriteString(why);
}

public Action T_EndEvent(Handle t, DataPack dp)
{
	g_endTimer = null;
	char why[96];
	dp.Reset();
	dp.ReadString(why, sizeof(why));
	EndEvent(why);
	return Plugin_Stop;
}

public void OnMapStart()
{
	GetCurrentMap(g_mapName, sizeof(g_mapName));
	for (int i = 0; i < MAX_BLIGHT; i++) g_b[i].ref = INVALID_ENT_REFERENCE;
	g_partCount = 0;
	g_fake = 0;
	g_leadupActive = false;
	g_eventActive = false;
	g_leadupTimer = null; g_thinkTimer = null; g_endTimer = null;
	g_crumbCount = 0; g_roomCount = 0;
	g_takenCount = 0;
	g_lastEvent = GetGameTime() - g_cvCooldown.FloatValue * 0.5;   // no random event in the first half-cooldown of a map

	for (int i = 1; i < sizeof(g_classModels); i++) PrecacheModel(g_classModels[i], true);
	PrecacheModel("models/bots/skeleton_sniper/skeleton_sniper.mdl", true);
	for (int i = 0; i < sizeof(g_screams); i++) PrecacheSound(g_screams[i], true);
	for (int i = 0; i < sizeof(g_lures); i++) PrecacheSound(g_lures[i], true);
	for (int i = 0; i < sizeof(g_footsteps); i++) PrecacheSound(g_footsteps[i], true);
	for (int i = 0; i < sizeof(g_flesh); i++) PrecacheSound(g_flesh[i], true);
	for (int i = 0; i < sizeof(g_thanks); i++) PrecacheSound(g_thanks[i], true);
	PrecacheHelpLines(false);
	for (int i = 0; i < MAX_HALLU; i++) g_h[i].ref = INVALID_ENT_REFERENCE;
	g_ccPrecached = false;
	g_ccLoaded = LibraryExists("tf2cc");
	CCActive();

	CreateTimer(1.0, T_MapSetup, _, TIMER_FLAG_NO_MAPCHANGE);
	LoadWebhook();
	CreateTimer(g_cvInterval.FloatValue, T_Check, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
	CreateTimer(3.0, T_Crumbs, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

public void OnMapEnd()
{
	KickFake();
	RestoreQuota();
	g_eventActive = false;
	g_leadupTimer = null; g_thinkTimer = null; g_endTimer = null;
}

// kill switch: a flag file in sourcemod/data, applied after every config exec so the
// generated cfg (sm_serverblight_enabled 1) can't turn it back on after a restart
void KillSwitchPath(char[] path, int len)
{
	BuildPath(Path_SM, path, len, "data/serverblight_disabled.txt");
}

bool KillSwitchOn()
{
	char path[PLATFORM_MAX_PATH];
	KillSwitchPath(path, sizeof(path));
	return FileExists(path);
}

public void OnConfigsExecuted()
{
	if (KillSwitchOn() && g_cvEnabled.BoolValue)
	{
		g_cvEnabled.BoolValue = false;
		LogMessage("disabled by the kill switch (data/serverblight_disabled.txt); sm_serverblightfuckon re-enables");
	}
}

public void OnClientPutInServer(int client)
{
	g_lastMonsterHit[client] = 0.0;
	if (IsHuman(client)) RememberName(client);
	SDKHook(client, SDKHook_OnTakeDamage, OnPlayerTakeDamage);
}

public void OnClientDisconnect(int client)
{
	if (IsHuman(client)) RememberName(client);
	if (client == g_fake) g_fake = 0;
}

void OnEnabledChanged(ConVar cv, const char[] o, const char[] n)
{
	if (!cv.BoolValue)
	{
		EndEvent("disabled");
		KickFake();
	}
}

// ---------------------------------------------------------------- discord
// Messages are queued and sent one per 1.2 s (webhook rate limit), with mentions disabled so a
// player named "@everyone" cannot ping anyone. The webhook URL is read from SourceCord's config.
char g_webhook[512];
ArrayList g_discordQueue;
Handle g_discordTimer;

bool RipAvailable()
{
	return GetFeatureStatus(FeatureType_Native, "HTTPRequest.HTTPRequest") == FeatureStatus_Available;
}

void LoadWebhook()
{
	g_webhook[0] = 0;
	char rel[PLATFORM_MAX_PATH], path[PLATFORM_MAX_PATH];
	g_cvDiscordConfig.GetString(rel, sizeof(rel));
	if (!rel[0]) return;
	BuildPath(Path_SM, path, sizeof(path), "%s", rel);
	if (!FileExists(path)) { LogMessage("discord: %s not found; Discord relay off", rel); return; }
	KeyValues kv = new KeyValues("root");
	if (kv.ImportFromFile(path) && kv.JumpToKey("Discord"))
		kv.GetString("webhook_url", g_webhook, sizeof(g_webhook));
	delete kv;
	if (StrContains(g_webhook, "https://", false) != 0) g_webhook[0] = 0;
	LogMessage("discord: webhook %s (from %s)%s", g_webhook[0] ? "found" : "not found", rel, RipAvailable() ? "" : "; REST in Pawn extension missing, relay off");
}

// strip Discord markdown so names and chat show literally
void DiscordEscape(const char[] inp, char[] out, int len)
{
	int j = 0;
	for (int i = 0; inp[i] && j < len - 2; i++)
	{
		int ch = inp[i];
		if (ch == '*' || ch == '_' || ch == '~' || ch == '`' || ch == '|' || ch == '>' || ch == '\\')
			out[j++] = '\\';
		out[j++] = ch;
	}
	out[j] = 0;
}

void Discord(const char[] fmt, any ...)
{
	if (!g_cvDiscord.BoolValue || !g_webhook[0] || !RipAvailable()) return;
	char line[1200];
	VFormat(line, sizeof(line), fmt, 2);
	DiscordQueue(line);
}

// the appearance and despawn notices carry the server name and map, then the message on a new line
void DiscordHeader(const char[] fmt, any ...)
{
	if (!g_cvDiscord.BoolValue || !g_webhook[0] || !RipAvailable()) return;
	char msg[1024], host[128], ehost[256], line[1200];
	VFormat(msg, sizeof(msg), fmt, 2);
	FindConVar("hostname").GetString(host, sizeof(host));
	DiscordEscape(host, ehost, sizeof(ehost));
	Format(line, sizeof(line), "**%s** | `%s`\n%s", ehost, g_mapName, msg);
	DiscordQueue(line);
}

void DiscordQueue(const char[] line)
{
	if (g_discordQueue == null) g_discordQueue = new ArrayList(ByteCountToCells(1200));
	if (g_discordQueue.Length > 40) return;   // never flood
	g_discordQueue.PushString(line);
	if (g_discordTimer == null) g_discordTimer = CreateTimer(1.2, T_DiscordSend, _, TIMER_REPEAT);
}

public Action T_DiscordSend(Handle t)
{
	if (g_discordQueue == null || g_discordQueue.Length == 0 || !g_webhook[0] || !RipAvailable())
	{
		g_discordTimer = null;
		return Plugin_Stop;
	}
	char line[1200], name[64];
	g_discordQueue.GetString(0, line, sizeof(line));
	g_discordQueue.Erase(0);
	g_cvDiscordName.GetString(name, sizeof(name));
	JSONObject body = new JSONObject();
	body.SetString("username", name[0] ? name : "SERVERBLIGHT");
	body.SetString("content", line);
	JSONObject mentions = new JSONObject();
	JSONArray parse = new JSONArray();
	mentions.Set("parse", parse);
	body.Set("allowed_mentions", mentions);
	HTTPRequest req = new HTTPRequest(g_webhook);
	req.Post(body, OnDiscordPosted);
	delete parse;
	delete mentions;
	delete body;
	return Plugin_Continue;
}

public void OnDiscordPosted(HTTPResponse response, any value, const char[] error)
{
	if (error[0]) Dbg("discord post failed: %s", error);
	else if (view_as<int>(response.Status) >= 300) Dbg("discord post status %d", response.Status);
}

// ---------------------------------------------------------------- helpers
void Dbg(const char[] fmt, any ...)
{
	if (!g_cvDebug.BoolValue) return;
	char buf[256];
	VFormat(buf, sizeof(buf), fmt, 2);
	LogMessage("[debug] %s", buf);
}

bool MapAllowed()
{
	char maps[512];
	g_cvMaps.GetString(maps, sizeof(maps));
	TrimString(maps);
	if (!maps[0]) return true;
	char parts[16][64];
	int n = ExplodeString(maps, ",", parts, sizeof(parts), sizeof(parts[]));
	for (int i = 0; i < n; i++)
	{
		TrimString(parts[i]);
		if (parts[i][0] && StrEqual(parts[i], g_mapName, false)) return true;
	}
	return false;
}

bool IsHuman(int c)
{
	return c > 0 && c <= MaxClients && IsClientInGame(c) && !IsFakeClient(c) && !IsClientSourceTV(c) && !IsClientReplay(c);
}

int CountBots()
{
	int n = 0;
	for (int i = 1; i <= MaxClients; i++)
		if (IsClientInGame(i) && IsFakeClient(i) && i != g_fake && !IsClientSourceTV(i) && !IsClientReplay(i)) n++;
	return n;
}

int CountHumans()
{
	int n = 0;
	for (int i = 1; i <= MaxClients; i++) if (IsHuman(i)) n++;
	return n;
}

int BlightEnt(int slot)
{
	int e = EntRefToEntIndex(g_b[slot].ref);
	return (e > MaxClients && IsValidEntity(e)) ? e : -1;
}

int SlotOf(int ent)
{
	if (ent <= MaxClients) return -1;
	for (int i = 0; i < MAX_BLIGHT; i++)
		if (g_b[i].ref != INVALID_ENT_REFERENCE && BlightEnt(i) == ent) return i;
	return -1;
}

int MainSlot()
{
	for (int i = 0; i < MAX_BLIGHT; i++)
		if (g_b[i].main && BlightEnt(i) != -1) return i;
	return -1;
}

int CountBlights(bool copiesOnly)
{
	int n = 0;
	for (int i = 0; i < MAX_BLIGHT; i++)
		if (BlightEnt(i) != -1 && (!copiesOnly || !g_b[i].main)) n++;
	return n;
}

bool TraceFilterNoPlayers(int ent, int mask, any data)
{
	return ent > MaxClients && ent != data && SlotOf(ent) == -1;
}

// true if any living player (bots included) can see pos
bool VisibleToAnyone(const float pos[3], int ignore = -1)
{
	float eye[3], pt[3];
	static const float heights[3] = { 16.0, 48.0, 80.0 };
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsClientInGame(c) || !IsPlayerAlive(c) || IsClientSourceTV(c) || c == g_fake) continue;
		GetClientEyePosition(c, eye);
		for (int h = 0; h < 3; h++)
		{
			pt = pos; pt[2] += heights[h];
			TR_TraceRayFilter(eye, pt, MASK_VISIBLE, RayType_EndPoint, TraceFilterNoPlayers, ignore);
			if (!TR_DidHit() || TR_GetFraction() > 0.98) return true;
		}
	}
	return false;
}

float NearestPlayerDist(const float pos[3])
{
	float best = 999999.0, o[3];
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsClientInGame(c) || !IsPlayerAlive(c) || IsClientSourceTV(c) || c == g_fake) continue;
		GetClientAbsOrigin(c, o);
		float d = GetVectorDistance(o, pos);
		if (d < best) best = d;
	}
	return best;
}

// tf2cc is detected by its library ("tf2cc", registered by tf2cc_core) and its model files; tf2cc
// adds the files to the downloads table and precaches them itself, so clients already have them
bool CCActive()
{
	if (!g_cvTf2cc.BoolValue || !g_ccLoaded) return false;
	if (!g_ccPrecached)
	{
		for (int i = 0; i < sizeof(g_ccModels); i++)
			if (!FileExists(g_ccModels[i], true)) return false;
		for (int i = 0; i < sizeof(g_ccModels); i++) PrecacheModel(g_ccModels[i], true);
		for (int i = 0; i < sizeof(g_ccScreams); i++) PrecacheSound(g_ccScreams[i], true);
		for (int i = 0; i < sizeof(g_ccThanks); i++) PrecacheSound(g_ccThanks[i], true);
		PrecacheHelpLines(true);
		g_ccPrecached = true;
	}
	return true;
}

void PickScream(char[] out, int len)
{
	if (CCActive() && GetRandomFloat(0.0, 1.0) < g_cvTf2ccScreamShare.FloatValue)
		strcopy(out, len, g_ccScreams[GetRandomInt(0, sizeof(g_ccScreams) - 1)]);
	else
		strcopy(out, len, g_screams[GetRandomInt(0, sizeof(g_screams) - 1)]);
}

void ModelFor(int id, char[] out, int len)
{
	if (id >= 100) strcopy(out, len, g_ccModels[id - 100]);
	else strcopy(out, len, g_classModels[id]);
}

int RandomModelId()
{
	if (CCActive() && GetRandomInt(0, 10) < 2) return 100 + GetRandomInt(0, 1);
	return GetRandomInt(1, 9);
}

int RandomSkin(int id)
{
	if (id >= 100) return GetRandomInt(0, 1);          // tf2cc models: red/blue only
	// 0 red, 1 blue; 4/5 undead (Spy's undead skins live elsewhere, so not for him)
	if (g_cvUndeadSkins.BoolValue && id != 8 && GetRandomInt(0, 1)) return GetRandomInt(4, 5);
	return GetRandomInt(0, 1);
}

// ---------------------------------------------------------------- spawn spots
bool LevelOK(const float p[3])
{
	if (g_levelWindow <= 0.0 || !g_levelKnown) return true;
	return p[2] >= g_levelMin - g_levelWindow && p[2] <= g_levelMax + g_levelWindow;
}

bool InHurt(const float p[3])
{
	if (!g_cvAvoidHurt.BoolValue) return false;
	for (int r = 0; r < g_hurtCount; r++)
		if (p[0] >= g_hurtMin[r][0] && p[0] <= g_hurtMax[r][0] && p[1] >= g_hurtMin[r][1] && p[1] <= g_hurtMax[r][1]
			&& p[2] >= g_hurtMin[r][2] - 16.0 && p[2] <= g_hurtMax[r][2] + 8.0)
			return true;
	return false;
}

// spawn rooms (when sm_serverblight_avoid_spawnrooms) and death barriers (when sm_serverblight_avoid_hurt)
bool InKeepOut(const float p[3])
{
	return (g_cvAvoidSpawnRooms.BoolValue && InSpawnRoom(p)) || InHurt(p);
}

bool InSpawnRoom(const float p[3])
{
	for (int r = 0; r < g_roomCount; r++)
		if (p[0] >= g_roomMin[r][0] && p[0] <= g_roomMax[r][0] && p[1] >= g_roomMin[r][1] && p[1] <= g_roomMax[r][1]
			&& p[2] >= g_roomMin[r][2] - 16.0 && p[2] <= g_roomMax[r][2])
			return true;
	return false;
}

void AddCrumb(const float p[3], bool seed = false)
{
	if (InKeepOut(p)) return;
	for (int i = 0; i < g_crumbCount; i++)
		if (GetVectorDistance(g_crumbs[i], p) < 150.0)
		{
			if (!seed) g_crumbSeed[i] = false;   // a player stood here: confirmed walkable
			return;
		}
	if (g_crumbCount >= MAX_CRUMBS) return;
	g_crumbs[g_crumbCount] = p;
	g_crumbSeed[g_crumbCount] = seed;
	g_crumbNav[g_crumbCount] = -1;
	g_crumbCount++;
}

// spawn rooms (bounds of func_respawnroom brushes) and seed spots any map has: pickups,
// flags, control points, and so on. Grounded player positions are added as players move.
public Action T_MapSetup(Handle t)
{
	g_roomCount = 0;
	int e = -1;
	float o[3], mn[3], mx[3];
	while ((e = FindEntityByClassname(e, "func_respawnroom")) != -1 && g_roomCount < MAX_ROOMS)
	{
		GetEntPropVector(e, Prop_Send, "m_vecOrigin", o);
		GetEntPropVector(e, Prop_Send, "m_vecMins", mn);
		GetEntPropVector(e, Prop_Send, "m_vecMaxs", mx);
		for (int k = 0; k < 3; k++) { g_roomMin[g_roomCount][k] = o[k] + mn[k]; g_roomMax[g_roomCount][k] = o[k] + mx[k]; }
		g_roomCount++;
	}
	// player spawn heights, and this map's spawn-level window (configs/serverblight_maps.cfg)
	g_levelKnown = false;
	e = -1;
	while ((e = FindEntityByClassname(e, "info_player_teamspawn")) != -1)
	{
		GetEntPropVector(e, Prop_Data, "m_vecAbsOrigin", o);
		if (!g_levelKnown) { g_levelMin = o[2]; g_levelMax = o[2]; g_levelKnown = true; }
		else { if (o[2] < g_levelMin) g_levelMin = o[2]; if (o[2] > g_levelMax) g_levelMax = o[2]; }
	}
	g_levelWindow = g_cvLevelWindow.FloatValue;
	char mpath[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, mpath, sizeof(mpath), "configs/serverblight_maps.cfg");
	if (FileExists(mpath))
	{
		KeyValues kv = new KeyValues("serverblight_maps");
		if (kv.ImportFromFile(mpath) && kv.JumpToKey(g_mapName))
		{
			g_levelWindow = kv.GetFloat("spawn_level_window", g_levelWindow);
			// "avoid_spawnrooms" "0": this map is exempt from the spawn-room rule
			if (kv.GetNum("avoid_spawnrooms", 1) == 0 && g_roomCount > 0)
			{
				LogMessage("%s: exempt from the spawn-room rule (configs/serverblight_maps.cfg)", g_mapName);
				g_roomCount = 0;
			}
		}
		delete kv;
	}
	if (g_levelWindow > 0.0 && g_levelKnown)
		LogMessage("%s: spawn level %.0f..%.0f (player spawns %.0f..%.0f, window %.0f)", g_mapName, g_levelMin - g_levelWindow, g_levelMax + g_levelWindow, g_levelMin, g_levelMax, g_levelWindow);

	g_hurtCount = 0;
	e = -1;
	while ((e = FindEntityByClassname(e, "trigger_hurt")) != -1 && g_hurtCount < MAX_HURTS)
	{
		if (HasEntProp(e, Prop_Data, "m_flDamage") && GetEntPropFloat(e, Prop_Data, "m_flDamage") <= 0.0) continue;   // healing triggers
		GetEntPropVector(e, Prop_Data, "m_vecAbsOrigin", o);
		GetEntPropVector(e, Prop_Send, "m_vecMins", mn);
		GetEntPropVector(e, Prop_Send, "m_vecMaxs", mx);
		for (int k = 0; k < 3; k++) { g_hurtMin[g_hurtCount][k] = o[k] + mn[k]; g_hurtMax[g_hurtCount][k] = o[k] + mx[k]; }
		g_hurtCount++;
	}
	LoadNavAreas();
	// maps that are mostly spawn room (hangout maps): spawn-room rules would leave it nowhere to go
	if (g_roomCount > 0 && g_navExcluded > g_navAreas)
	{
		LogMessage("%s: spawn rooms cover most of the nav mesh; ignoring them on this map", g_mapName);
		g_roomCount = 0;
		g_crumbCount = 0;
		LoadNavAreas();
	}
	static const char classes[][] = { "item_healthkit_small", "item_healthkit_medium", "item_healthkit_full",
		"item_ammopack_small", "item_ammopack_medium", "item_ammopack_full", "item_teamflag",
		"team_control_point", "info_powerup_spawn", "tf_halloween_pickup", "info_target", "path_track" };
	for (int k = 0; k < sizeof(classes); k++)
	{
		e = -1;
		while ((e = FindEntityByClassname(e, classes[k])) != -1)
		{
			GetEntPropVector(e, Prop_Data, "m_vecAbsOrigin", o);
			// drop to the floor so path_track/info_target points in the air become standable spots
			float down[3];
			down = o; down[2] -= 512.0;
			TR_TraceRayFilter(o, down, MASK_PLAYERSOLID, RayType_EndPoint, TraceFilterNoPlayers, -1);
			if (!TR_DidHit()) continue;
			TR_GetEndPosition(o);
			if (TR_PointOutsideWorld(o)) continue;
			AddCrumb(o, true);
		}
	}
	Dbg("%s: %d spawn rooms, %d nav areas, %d spots in all", g_mapName, g_roomCount, g_navAreas, g_crumbCount);
	return Plugin_Stop;
}

// Reads area centres from maps/<map>.nav (Valve's nav format v16, TF sub-version 2; any version
// from 9 up is handled). These are exactly the spots a NextBot can stand on and path from.
// Areas narrower than 24 units or inside spawn rooms are skipped.
int NavFind(int a)
{
	while (g_navRoot[a] != a)
	{
		g_navRoot[a] = g_navRoot[g_navRoot[a]];
		a = g_navRoot[a];
	}
	return a;
}

int NearestNavArea(const float pos[3])
{
	int best = -1;
	float bd = 0.0;
	for (int a = 0; a < g_navTotal; a++)
	{
		float d = GetVectorDistance(g_navCenter[a], pos, true);
		if (best == -1 || d < bd) { best = a; bd = d; }
	}
	return best;
}

// mesh pieces that living players stand on: spots elsewhere are unreachable for a walker
int g_reach[MAXPLAYERS + 1];
int g_reachCount;

void ComputeReach()
{
	g_reachCount = 0;
	if (g_navTotal == 0) return;
	float o[3];
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsClientInGame(c) || !IsPlayerAlive(c) || c == g_fake || IsClientSourceTV(c)) continue;
		GetClientAbsOrigin(c, o);
		int a = NearestNavArea(o);
		if (a == -1) continue;
		int r = g_navRoot[a];
		bool have = false;
		for (int i = 0; i < g_reachCount; i++) if (g_reach[i] == r) { have = true; break; }
		if (!have) g_reach[g_reachCount++] = r;
	}
}

bool CrumbReachable(int i)
{
	if (g_reachCount == 0 || g_crumbNav[i] < 0) return true;
	int r = g_navRoot[g_crumbNav[i]];
	for (int k = 0; k < g_reachCount; k++) if (g_reach[k] == r) return true;
	return false;
}

// The file is read into memory in one go and parsed from there (seeking inside VPK-backed files
// through SourceMod's File API proved unreliable).
int NavU8(int[] b, int &o)  { return b[o++] & 0xFF; }
int NavU16(int[] b, int &o) { int v = (b[o] & 0xFF) | ((b[o + 1] & 0xFF) << 8); o += 2; return v; }
int NavI32(int[] b, int &o) { int v = (b[o] & 0xFF) | ((b[o + 1] & 0xFF) << 8) | ((b[o + 2] & 0xFF) << 16) | ((b[o + 3] & 0xFF) << 24); o += 4; return v; }
float NavF(int[] b, int &o) { return view_as<float>(NavI32(b, o)); }

void LoadNavAreas()
{
	g_navAreas = 0;
	g_navTotal = 0;
	char path[PLATFORM_MAX_PATH];
	Format(path, sizeof(path), "maps/%s.nav", g_mapName);
	int size = FileSize(path, true);
	if (size > 2400000) { LogMessage("%s is too large to read (%d bytes); using recorded player positions", path, size); return; }
	File f = size > 24 ? OpenFile(path, "rb", true) : null;
	if (f == null) { LogMessage("no nav file for %s; using recorded player positions", g_mapName); return; }
	int[] b = new int[size + 8];
	int got = f.Read(b, size, 1);
	delete f;
	if (got < size) { LogMessage("%s: short read (%d of %d bytes)", path, got, size); return; }
	int o = 0;
	int magic = NavI32(b, o), ver = NavI32(b, o);
	if (magic != 0xFEEDFACE || ver < 9 || ver > 16) { LogMessage("%s: unsupported nav file (version %d)", path, ver); return; }
	int sub = ver >= 10 ? NavI32(b, o) : 0;
	if (ver >= 4) o += 4;                // bsp size
	if (ver >= 14) o += 1;               // analyzed
	if (ver >= 5)
	{
		int places = NavU16(b, o);
		for (int i = 0; i < places; i++) { int l = NavU16(b, o); o += l; }
		if (ver > 12) o += 1;            // has unnamed areas
	}
	int n = NavI32(b, o);
	float nw[3], se[3];
	int parsed = 0, narrow = 0, inRoom = 0;
	if (n > MAX_NAV) n = MAX_NAV;
	int[] ids = new int[n + 1];
	int maxConn = size / 4;
	int[] cFrom = new int[maxConn + 1];
	int[] cTo = new int[maxConn + 1];
	int nConn = 0;
	g_navTotal = 0;
	for (int a = 0; a < n && o < size - 32; a++)
	{
		parsed++;
		ids[a] = NavI32(b, o);                        // id
		o += ver >= 13 ? 4 : 2;                       // attributes
		nw[0] = NavF(b, o); nw[1] = NavF(b, o); nw[2] = NavF(b, o);
		se[0] = NavF(b, o); se[1] = NavF(b, o); se[2] = NavF(b, o);
		float neZ = NavF(b, o), swZ = NavF(b, o);
		for (int d = 0; d < 4; d++)                                             // connections
		{
			int c = NavI32(b, o);
			for (int k = 0; k < c; k++)
			{
				int to = NavI32(b, o);
				if (nConn < maxConn) { cFrom[nConn] = a; cTo[nConn] = to; nConn++; }
			}
		}
		{ int h = NavU8(b, o); o += 17 * h; }                                   // hiding spots
		if (ver < 15) { int eat = NavU8(b, o); o += 14 * eat; }                 // old approach areas
		int enc = NavI32(b, o);
		for (int e = 0; e < enc; e++) { o += 10; int sc = NavU8(b, o); o += 5 * sc; }
		o += 2;                                                                 // place
		for (int d = 0; d < 2; d++) { int c = NavI32(b, o); o += 4 * c; }       // ladders
		o += 8;                                                                 // earliest occupy times
		if (ver >= 11) o += 16;                                                 // light intensity
		if (ver >= 16) { int vc = NavI32(b, o); o += 5 * vc; o += 4; }          // visibility
		if (sub > 1) o += 4;                                                    // TF attributes
		if (o > size) break;

		float c[3];
		c[0] = (nw[0] + se[0]) * 0.5; c[1] = (nw[1] + se[1]) * 0.5; c[2] = (nw[2] + se[2] + neZ + swZ) * 0.25;
		g_navCenter[a] = c;
		g_navRoot[a] = a;
		g_navTotal = a + 1;
		if (se[0] - nw[0] < 24.0 || se[1] - nw[1] < 24.0) { narrow++; continue; }
		if (InKeepOut(c)) { inRoom++; continue; }
		if (g_crumbCount >= MAX_CRUMBS) continue;
		g_crumbs[g_crumbCount] = c;
		g_crumbSeed[g_crumbCount] = false;
		g_crumbNav[g_crumbCount] = a;
		g_crumbCount++;
		g_navAreas++;
	}
	// connections (by area id) -> union-find over area indices. Connections are one-way in the
	// file; treating them as two-way groups the mesh into the pieces a walker can move within.
	StringMap idx = new StringMap();
	char key[16];
	for (int a = 0; a < g_navTotal; a++) { IntToString(ids[a], key, sizeof(key)); idx.SetValue(key, a); }
	for (int k = 0; k < nConn; k++)
	{
		int to;
		IntToString(cTo[k], key, sizeof(key));
		if (!idx.GetValue(key, to)) continue;
		int ra = NavFind(cFrom[k]), rb = NavFind(to);
		if (ra != rb) g_navRoot[ra] = rb;
	}
	delete idx;
	for (int a = 0; a < g_navTotal; a++) g_navRoot[a] = NavFind(a);
	int roots = 0;
	for (int a = 0; a < g_navTotal; a++) if (g_navRoot[a] == a) roots++;
	g_navExcluded = inRoom;
	LogMessage("%s: nav v%d.%d, %d areas, %d used as spots (%d narrow, %d in spawn rooms or death barriers), %d connections, %d connected pieces", g_mapName, ver, sub, n, g_navAreas, narrow, inRoom, nConn, roots);
}

public Action T_Crumbs(Handle t)
{
	if (g_navAreas > 0) return Plugin_Continue;
	float p[3];
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsClientInGame(c) || !IsPlayerAlive(c) || c == g_fake) continue;
		if (!(GetEntityFlags(c) & FL_ONGROUND) || GetEntProp(c, Prop_Send, "m_nWaterLevel") > 1) continue;
		GetClientAbsOrigin(c, p);
		AddCrumb(p);
	}
	return Plugin_Continue;
}

// a far spot: among candidates meeting the distance tier (and hidden if asked), take the
// farthest of a few random picks, so it is far away without always using the same corner
bool FindHiddenSpot(float out[3], bool requireHidden)
{
	if (g_crumbCount == 0) return false;
	float minDist = g_cvSpawnMinDist.FloatValue;
	float tiers[4];
	tiers[0] = minDist; tiers[1] = minDist * 0.6; tiers[2] = minDist * 0.3; tiers[3] = 0.0;
	static int valid[MAX_CRUMBS];
	static float dist[MAX_CRUMBS];
	ComputeReach();
	// spots players stood on first; map seeds only when nothing else fits
	for (int pass = 0; pass < 8; pass++)
	{
		int tier = pass % 4;
		bool seeds = pass >= 4;
		int n = 0;
		for (int i = 0; i < g_crumbCount; i++)
		{
			if (g_crumbSeed[i] != seeds || !CrumbReachable(i) || !LevelOK(g_crumbs[i])) continue;
			float d = NearestPlayerDist(g_crumbs[i]);
			if (d < tiers[tier]) continue;
			if (requireHidden && VisibleToAnyone(g_crumbs[i])) continue;
			valid[n] = i; dist[n] = d; n++;
		}
		if (n == 0) continue;
		int best = -1;
		for (int pick = 0; pick < 4; pick++)
		{
			int k = GetRandomInt(0, n - 1);
			if (best == -1 || dist[k] > dist[best]) best = k;
		}
		out = g_crumbs[valid[best]];
		Dbg("spot tier %d%s of %d candidates, nearest player %.0f", tier, seeds ? " (map seed)" : "", n, dist[best]);
		return true;
	}
	return false;
}

float NearestHumanDist(const float pos[3])
{
	float best = 999999.0, o[3];
	bool anyAlive = false;
	for (int c = 1; c <= MaxClients; c++)
		if (IsHuman(c) && IsPlayerAlive(c)) { anyAlive = true; break; }
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsClientInGame(c) || IsClientSourceTV(c) || c == g_fake) continue;
		if (anyAlive ? !(IsHuman(c) && IsPlayerAlive(c)) : !IsPlayerAlive(c)) continue;
		GetClientAbsOrigin(c, o);
		float d = GetVectorDistance(o, pos);
		if (d < best) best = d;
	}
	return best;
}

// the walkable spot farthest from every human (living humans; all living players if none) that
// no living player can see: walk the spots from farthest down until one is unseen
bool FindFarthestFromHumans(float out[3], bool requireHidden)
{
	if (g_crumbCount == 0) return false;
	static float dist[MAX_CRUMBS];
	static bool used[MAX_CRUMBS];
	bool haveReal = false;
	ComputeReach();
	for (int i = 0; i < g_crumbCount; i++)
	{
		dist[i] = NearestHumanDist(g_crumbs[i]);
		used[i] = !CrumbReachable(i) || !LevelOK(g_crumbs[i]);
		if (!g_crumbSeed[i]) haveReal = true;
	}
	// walk down from the farthest, collect the first `pool` unseen spots, pick one at random
	int pool = g_cvSpawnPool.IntValue, got = 0;
	int picks[50];
	for (int tries = 0; tries < 120 && got < pool; tries++)
	{
		int best = -1;
		for (int i = 0; i < g_crumbCount; i++)
		{
			if (used[i] || (haveReal && g_crumbSeed[i])) continue;
			if (best == -1 || dist[i] > dist[best]) best = i;
		}
		if (best == -1) break;
		used[best] = true;
		if (requireHidden && VisibleToAnyone(g_crumbs[best])) continue;
		// keep the picks apart so the pool isn't one corner several times
		bool near = false;
		for (int k = 0; k < got; k++) if (GetVectorDistance(g_crumbs[picks[k]], g_crumbs[best]) < 400.0) { near = true; break; }
		if (near) continue;
		picks[got++] = best;
	}
	if (got == 0) return false;
	int pick = picks[GetRandomInt(0, got - 1)];
	out = g_crumbs[pick];
	Dbg("spawn spot: %.0f from the nearest human (one of %d far unseen spots)", dist[pick], got);
	return true;
}

bool FindFarthestSpot(float out[3])
{
	float best = -1.0;
	for (int i = 0; i < g_crumbCount; i++)
	{
		if (!LevelOK(g_crumbs[i])) continue;
		float d = NearestPlayerDist(g_crumbs[i]);
		if (d > best) { best = d; out = g_crumbs[i]; }
	}
	return best >= 0.0;
}

// ---------------------------------------------------------------- random events
public Action T_Check(Handle t)
{
	if (!g_cvEnabled.BoolValue || !g_cvRandom.BoolValue || !MapAllowed()) return Plugin_Continue;
	if (MainSlot() != -1 || g_leadupActive) return Plugin_Continue;
	int humans = CountHumans();
	if (humans == 0 || humans < g_cvMinHumans.IntValue) return Plugin_Continue;
	if (!g_cvAllowBots.BoolValue && CountBots() > 0) return Plugin_Continue;
	if (g_cvRequireNav.BoolValue && g_navAreas == 0) return Plugin_Continue;
	if (GetGameTime() - g_lastEvent < g_cvCooldown.FloatValue) return Plugin_Continue;
	float chance = g_cvChance.FloatValue * HumanChanceScale(humans);
	if (GetRandomFloat(0.0, 1.0) >= chance) return Plugin_Continue;
	Dbg("random event starts (%d humans, chance %.4f)", humans, chance);
	g_leadupRandom = true;
	StartEvent(g_cvLeadup.BoolValue);
	return Plugin_Continue;
}

float HumanChanceScale(int humans)
{
	char list[256], parts[16][16];
	g_cvChanceByHumans.GetString(list, sizeof(list));
	int n = ExplodeString(list, ",", parts, sizeof(parts), sizeof(parts[]));
	if (n <= 0 || humans <= 0) return 1.0;
	int i = humans - 1;
	if (i >= n) i = n - 1;
	return StringToFloat(parts[i]);
}

void StartEvent(bool leadup)
{
	g_lastEvent = GetGameTime();
	BeginEvent();
	if (!leadup)
	{
		SpawnMainHidden(-1);
		return;
	}
	g_leadupActive = true;
	g_leadupStep = 0;
	g_leadupSteps = g_cvLeadupSteps.IntValue;
	DiscordHeader(":warning: **SERVERBLIGHT EVENT STARTED** - something is stirring (lead-up).");
	ScheduleLeadup();
}

void ScheduleLeadup()
{
	float avg = g_cvLeadupTime.FloatValue / float(g_leadupSteps + 1);
	g_leadupTimer = CreateTimer(GetRandomFloat(avg * 0.5, avg * 1.5), T_Leadup, _, TIMER_FLAG_NO_MAPCHANGE);
}

void StopLeadup()
{
	g_leadupActive = false;
	delete g_leadupTimer;
}

public Action T_Leadup(Handle t)
{
	g_leadupTimer = null;
	if (!g_leadupActive) return Plugin_Stop;
	if (!g_cvEnabled.BoolValue || CountHumans() == 0 || (g_leadupRandom && !g_cvAllowBots.BoolValue && CountBots() > 0))
	{
		g_leadupActive = false;
		g_eventActive = true;
		EndEvent(!g_cvEnabled.BoolValue ? "disabled" : (CountHumans() == 0 ? "every player left" : "bots joined"));
		return Plugin_Stop;
	}
	if (g_leadupStep >= g_leadupSteps)
	{
		g_leadupActive = false;
		SpawnMainHidden(-1);
		return Plugin_Stop;
	}
	g_leadupStep++;
	PlayAnyBeat();
	ScheduleLeadup();
	return Plugin_Stop;
}

void PlayAnyBeat()
{
	for (int tries = 0; tries < 12; tries++)
		if (PlayBeat()) return;
}

// ---------------------------------------------------------------- paranoia beats
bool IsPresentName(const char[] n)
{
	char cn[MAX_NAME_LENGTH];
	for (int c = 1; c <= MaxClients; c++)
		if (IsHuman(c)) { GetClientName(c, cn, sizeof(cn)); if (StrEqual(cn, n)) return true; }
	return false;
}

void RememberName(int client)
{
	char n[MAX_NAME_LENGTH];
	GetClientName(client, n, sizeof(n));
	int t = GetClientTeam(client);
	for (int i = 0; i < MAX_RECENT; i++)
		if (g_recentTime[i] > 0.0 && StrEqual(g_recentName[i], n))
		{
			g_recentTime[i] = GetEngineTime();
			if (t >= 2) g_recentTeam[i] = t;
			return;
		}
	strcopy(g_recentName[g_recentNext], MAX_NAME_LENGTH, n);
	g_recentTeam[g_recentNext] = t >= 2 ? t : GetRandomInt(2, 3);
	g_recentTime[g_recentNext] = GetEngineTime();
	g_recentNext = (g_recentNext + 1) % MAX_RECENT;
}

// a real name: wantPresent 1 = on the server now, 0 = joined/left recently but gone now, -1 = either
bool PickRealName(int wantPresent, char[] out, int len, int &team, bool &dead)
{
	char names[MAXPLAYERS + MAX_RECENT][MAX_NAME_LENGTH];
	int teams[MAXPLAYERS + MAX_RECENT], n = 0;
	bool deads[MAXPLAYERS + MAX_RECENT];
	if (wantPresent != 0 && g_cvImpersonatePresent.BoolValue)
		for (int c = 1; c <= MaxClients; c++)
		{
			if (!IsHuman(c) || GetClientTeam(c) < 2) continue;
			GetClientName(c, names[n], MAX_NAME_LENGTH);
			teams[n] = GetClientTeam(c);
			deads[n] = !IsPlayerAlive(c);
			n++;
		}
	if (wantPresent != 1)
	{
		float now = GetEngineTime(), win = g_cvRecentWindow.FloatValue;
		for (int i = 0; i < MAX_RECENT; i++)
		{
			if (g_recentTime[i] <= 0.0 || now - g_recentTime[i] > win || IsPresentName(g_recentName[i])) continue;
			strcopy(names[n], MAX_NAME_LENGTH, g_recentName[i]);
			teams[n] = g_recentTeam[i];
			deads[n] = true;   // gone players speak as the dead
			n++;
		}
	}
	if (n == 0) return false;
	int k = GetRandomInt(0, n - 1);
	strcopy(out, len, names[k]);
	team = teams[k];
	dead = deads[k];
	return true;
}

bool UseRealName()
{
	return GetRandomFloat(0.0, 1.0) < g_cvRealNames.FloatValue;
}

// one beat; false if the chosen beat is disabled or impossible
bool PlayBeat()
{
	// a third of the time, speak as someone it already took
	if (g_cvAssimilate.BoolValue && g_takenCount > 0 && GetRandomInt(0, 2) == 0 && g_cvChat.BoolValue)
	{
		int v = GetRandomInt(0, g_takenCount - 1);
		char text[128];
		if (!g_cvEcho.BoolValue || !FindEchoFor(g_taken[v], text, sizeof(text)))
			strcopy(text, sizeof(text), GetRandomInt(0, 1) ? "I'm having so much fun!" : "we go together");
		FakeChat(g_taken[v], g_takenTeam[v], true, text);
		return true;
	}
	if (g_lineCount == 0) return false;
	char line[192], f[4][128];
	strcopy(line, sizeof(line), g_lines[GetRandomInt(0, g_lineCount - 1)]);
	int n = ExplodeString(line, "|", f, sizeof(f), sizeof(f[]));
	if (n < 1) return false;
	if (StrEqual(f[0], "chat"))
	{
		if (!g_cvChat.BoolValue || n < 4) return false;
		bool dead = StrContains(f[2], "dead") == 0;
		int team = StrContains(f[2], "blue") != -1 ? 3 : (StrContains(f[2], "red") != -1 ? 2 : 0);
		char real[MAX_NAME_LENGTH], text[128];
		if (UseRealName() && PickRealName(-1, real, sizeof(real), team, dead))
		{
			// their own earlier words when there are some, otherwise the lore line in their name
			if (!g_cvEcho.BoolValue || !FindEchoFor(real, text, sizeof(text))) strcopy(text, sizeof(text), f[3]);
			FakeChat(real, team, dead, text);
			return true;
		}
		FakeChat(f[1], team, dead, f[3]);
		return true;
	}
	if (StrEqual(f[0], "join"))
	{
		if (!g_cvFakeJoin.BoolValue) return false;
		char real[MAX_NAME_LENGTH];
		int t; bool d;
		// someone who left earlier "joins" again
		bool useReal = UseRealName() && PickRealName(0, real, sizeof(real), t, d) && !SB_IsBlocked(real);
		PrintToChatAll("\x01%s has joined the game", useReal ? real : f[1]);
		if (g_cvDiscordBeats.BoolValue) { char en[96]; DiscordEscape(useReal ? real : f[1], en, sizeof(en)); Discord(":inbox_tray: %s has joined the game", en); }
		return true;
	}
	if (StrEqual(f[0], "leave"))
	{
		if (!g_cvFakeJoin.BoolValue) return false;
		char real[MAX_NAME_LENGTH];
		int t; bool d;
		// a player who is still here "leaves"
		bool useReal = UseRealName() && PickRealName(1, real, sizeof(real), t, d) && !SB_IsBlocked(real);
		PrintToChatAll("\x01%s left the game (%s)", useReal ? real : f[1], (n > 2 && f[2][0]) ? f[2] : "Disconnect by user.");
		if (g_cvDiscordBeats.BoolValue) { char en[96]; DiscordEscape(useReal ? real : f[1], en, sizeof(en)); Discord(":outbox_tray: %s left the game", en); }
		return true;
	}
	if (StrEqual(f[0], "center"))
	{
		if (!g_cvCenter.BoolValue || n < 4) return false;
		PrintCenterTextAll("%s", f[3]);
		if (g_cvDiscordBeats.BoolValue) Discord(":bangbang: **%s**", f[3]);
		return true;
	}
	if (StrEqual(f[0], "echo"))
	{
		if (!g_cvEcho.BoolValue || g_echoCount == 0) return false;
		int i = GetRandomInt(0, g_echoCount - 1);
		FakeChat(g_echoName[i], g_echoTeam[i], !IsPresentName(g_echoName[i]) || GetRandomInt(0, 1) == 1, g_echoText[i]);
		return true;
	}
	if (StrEqual(f[0], "sound"))
	{
		if (!g_cvLureSounds.BoolValue) return false;
		float pos[3];
		if (!FindHiddenSpot(pos, true)) return false;
		pos[2] += 40.0;
		if (StrEqual(f[1], "lure"))
			EmitAmbientSound(g_lures[GetRandomInt(0, sizeof(g_lures) - 1)], pos, SOUND_FROM_WORLD, 85, SND_NOFLAGS, 0.8, GetRandomInt(60, 75));
		else if (StrEqual(f[1], "steps"))
		{
			DataPack dp;
			CreateDataTimer(0.55, T_DistantStep, dp, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
			dp.WriteFloat(pos[0]); dp.WriteFloat(pos[1]); dp.WriteFloat(pos[2]); dp.WriteCell(6);
		}
		else
		{
			char snd[PLATFORM_MAX_PATH];
			PickScream(snd, sizeof(snd));
			EmitAmbientSound(snd, pos, SOUND_FROM_WORLD, 90, SND_NOFLAGS, 0.9, GetRandomInt(55, 75));
		}
		return true;
	}
	return false;
}

public Action T_DistantStep(Handle t, DataPack dp)
{
	dp.Reset();
	float p[3];
	p[0] = dp.ReadFloat(); p[1] = dp.ReadFloat(); p[2] = dp.ReadFloat();
	int left = dp.ReadCell();
	EmitAmbientSound(g_footsteps[GetRandomInt(0, 1)], p, SOUND_FROM_WORLD, g_cvFootstepLevel.IntValue - 5, SND_NOFLAGS, 0.9, GetRandomInt(95, 105));
	if (left <= 1) return Plugin_Stop;
	dp.Reset();   // rewrite in place with the counter decremented
	dp.WriteFloat(p[0]); dp.WriteFloat(p[1]); dp.WriteFloat(p[2]); dp.WriteCell(left - 1);
	return Plugin_Continue;
}

// TF2 chat format: team-coloured name, " :  ", message; "*DEAD* " in front for dead players
void FakeChat(const char[] name, int team, bool dead, const char[] text)
{
	if (SB_IsBlocked(name) || SB_IsBlocked(text)) return;
	char color[8];
	switch (team)
	{
		case 2: strcopy(color, sizeof(color), "FF3F3F");
		case 3: strcopy(color, sizeof(color), "99CCFF");
		default: strcopy(color, sizeof(color), "CCCCCC");
	}
	PrintToChatAll("\x01%s\x07%s%s\x01 :  %s", dead ? "*DEAD* " : "", color, name, text);
	if ((g_eventActive || g_leadupActive) && GetRandomFloat(0.0, 1.0) < g_cvHalluChance.FloatValue)
		SpawnHallucination(team, name);
	if (g_cvChatFlesh.BoolValue)
		EmitSoundToAll(g_flesh[GetRandomInt(0, sizeof(g_flesh) - 1)], SOUND_FROM_PLAYER, SNDCHAN_AUTO, SNDLEVEL_NORMAL, SND_NOFLAGS, g_cvChatFleshVolume.FloatValue, GetRandomInt(85, 110));
	if (g_cvDiscordBeats.BoolValue)
	{
		char en[96], et[300];
		DiscordEscape(name, en, sizeof(en));
		DiscordEscape(text, et, sizeof(et));
		Discord(":speech_balloon: %s%s: %s", dead ? "(dead) " : "", en, et);
	}
}

bool FindEchoFor(const char[] name, char[] out, int len)
{
	int found = 0;
	for (int i = 0; i < g_echoCount; i++)
	{
		if (!StrEqual(g_echoName[i], name)) continue;
		found++;
		if (GetRandomInt(1, found) == 1) strcopy(out, len, g_echoText[i]);
	}
	return found > 0;
}

public void OnClientSayCommand_Post(int client, const char[] command, const char[] sArgs)
{
	if (!IsHuman(client) || !sArgs[0] || sArgs[0] == '!' || sArgs[0] == '/' || sArgs[0] == '@') return;
	if (StrEqual(command, "say_team")) return;   // only lines everyone already saw
	char who[MAX_NAME_LENGTH];
	GetClientName(client, who, sizeof(who));
	if (SB_IsBlocked(sArgs) || SB_IsBlocked(who)) return;
	GetClientName(client, g_echoName[g_echoNext], MAX_NAME_LENGTH);
	strcopy(g_echoText[g_echoNext], 128, sArgs);
	g_echoTeam[g_echoNext] = GetClientTeam(client);
	g_echoNext = (g_echoNext + 1) % MAX_ECHO;
	if (g_echoCount < MAX_ECHO) g_echoCount++;
}

void LoadLines()
{
	g_lineCount = 0;
	char path[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, path, sizeof(path), "configs/serverblight_lines.txt");
	File f = OpenFile(path, "r");
	if (f != null)
	{
		char line[192];
		while (g_lineCount < MAX_LINES && f.ReadLine(line, sizeof(line)))
		{
			TrimString(line);
			if (!line[0] || (line[0] == '/' && line[1] == '/')) continue;
			strcopy(g_lines[g_lineCount++], sizeof(g_lines[]), line);
		}
		delete f;
	}
	if (g_lineCount == 0)
		for (int i = 0; i < sizeof(g_defaultLines) && i < MAX_LINES; i++)
			strcopy(g_lines[g_lineCount++], sizeof(g_lines[]), g_defaultLines[i]);
}

// ---------------------------------------------------------------- bodies
bool SpawnMainHidden(int admin)
{
	float pos[3];
	bool found = FindFarthestFromHumans(pos, g_cvSpawnHidden.BoolValue);
	// a manual spawn falls back to the farthest known spot even if someone can see it
	if (!found && admin >= 0) found = FindFarthestSpot(pos);
	if (!found)
	{
		if (admin >= 0) ReplyToCommand(admin, "[Serverblight] no spawn spot found (no recorded positions yet?)");
		LogMessage("no hidden spawn spot found on %s (%d candidates)", g_mapName, g_crumbCount);
		return false;
	}
	return SpawnBlight(pos, true, "", -1) != -1;
}

int FreeSlot()
{
	for (int i = 0; i < MAX_BLIGHT; i++)
		if (BlightEnt(i) == -1) return i;
	return -1;
}

// main = the amalgam; otherwise a copy wearing `model` (empty = random class) with `skin` (-1 = random)
int SpawnBlight(const float pos[3], bool main, const char[] model, int skin)
{
	if (main && MainSlot() != -1) return -1;
	int slot = FreeSlot();
	if (slot == -1) return -1;
	int z = CreateEntityByName("tf_zombie");
	if (z == -1) { LogError("could not create tf_zombie"); return -1; }
	float ang[3];
	ang[1] = GetRandomFloat(0.0, 360.0);
	TeleportEntity(z, pos, ang, NULL_VECTOR);
	DispatchSpawn(z);            // team 0 -> Spawn() moves it to TF_TEAM_HALLOWEEN: hunts both teams
	ActivateEntity(z);

	// swap to a class model before its first think, so its body code caches this model's
	// pose parameters and run/swing activities (class models have no ACT_TRANSITION, so the
	// spawn animation resolves to sequence 0 and ends at once)
	int modelId = 0;
	char mdl[PLATFORM_MAX_PATH];
	if (main) mdl[0] = 0;   // the main body walks as the skeleton; the mass rides on it
	else if (model[0] && IsModelPrecached(model)) strcopy(mdl, sizeof(mdl), model);
	else { modelId = RandomModelId(); ModelFor(modelId, mdl, sizeof(mdl)); }
	if (mdl[0])
	{
		SetEntityModel(z, mdl);
		SetEntProp(z, Prop_Send, "m_nSkin", skin >= 0 ? skin : RandomSkin(modelId > 0 ? modelId : 1));
	}

	int hp = main ? g_cvHealth.IntValue : g_cvCopyHealth.IntValue;
	SetEntProp(z, Prop_Data, "m_iHealth", hp);
	SetEntProp(z, Prop_Data, "m_iMaxHealth", hp);
	SetEntPropFloat(z, Prop_Send, "m_flModelScale", main ? g_cvScale.FloatValue : g_cvCopyScale.FloatValue);
	if (HasEntProp(z, Prop_Send, "m_flHeadScale"))
		SetEntPropFloat(z, Prop_Send, "m_flHeadScale", g_cvHeadScale.FloatValue);

	float now = GetGameTime();
	g_b[slot].ref = EntIndexToEntRef(z);
	g_b[slot].main = main;
	g_b[slot].dying = false;
	g_b[slot].spawnedAt = now;
	g_b[slot].despawnAt = now + (main ? g_cvLifetime.FloatValue : g_cvCopyLifetime.FloatValue);
	g_b[slot].nextScream = now + GetRandomFloat(1.0, 3.0);
	g_b[slot].stride = 0.0;
	g_b[slot].lastPos = pos;
	g_b[slot].outside = pos;
	g_b[slot].anchor = pos;
	g_b[slot].anchorTime = now;
	SDKHook(z, SDKHook_OnTakeDamage, OnBlightTakeDamage);

	if (main)
	{
		g_partCount = 0;
		if (g_cvAmalgam.BoolValue)
		{
			BuildBall(z);
			SetEntityRenderMode(z, RENDER_TRANSCOLOR);
			SetEntityRenderColor(z, 255, 255, 255, 0);
		}
		g_nextHuntBeat = now + GetRandomFloat(g_cvHuntBeatMin.FloatValue, g_cvHuntBeatMax.FloatValue);
		for (int i = 0; i < sizeof(g_burstTimes); i++) g_burstTimes[i] = 0.0;
	}
	if (g_cvKillfeed.BoolValue) EnsureFake();
	if (g_thinkTimer == null)
		g_thinkTimer = CreateTimer(0.1, T_Think, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
	LogMessage("Serverblight %s (%s) appeared on %s at %.0f %.0f %.0f", main ? "main body" : "copy", mdl[0] ? mdl : "skeleton", g_mapName, pos[0], pos[1], pos[2]);
	if (main)
	{
		BeginEvent();
		g_eventAppeared = true;
		CreateTimer(3.0, T_ObjectiveCheck, _, TIMER_FLAG_NO_MAPCHANGE);
		if (g_cvObserver.BoolValue) AttachObserver(z);
		DiscordHeader(":skull: **SERVERBLIGHT HAS SPAWNED.** (%d human%s on)", CountHumans(), CountHumans() == 1 ? "" : "s");
	}
	return slot;
}

// a chase camera behind and above the main body: info_observer_point entities are in TF2's
// spectator cycle, so spectators can watch it; parented, the camera follows and turns with it
int g_observer = INVALID_ENT_REFERENCE;

void AttachObserver(int z)
{
	RemoveObserver();
	int o = CreateEntityByName("info_observer_point");
	if (o == -1) return;
	DispatchKeyValue(o, "StartDisabled", "0");
	DispatchKeyValue(o, "match_summary", "0");
	DispatchKeyValue(o, "defaultwelcome", "0");
	DispatchKeyValue(o, "fov", "90");
	DispatchSpawn(o);
	float zo[3], za[3], fwd[3], wp[3], wa[3];
	GetEntPropVector(z, Prop_Send, "m_vecOrigin", zo);
	GetEntPropVector(z, Prop_Data, "m_angRotation", za);
	GetAngleVectors(za, fwd, NULL_VECTOR, NULL_VECTOR);
	for (int k = 0; k < 3; k++) wp[k] = zo[k] - fwd[k] * 220.0;
	wp[2] += 140.0;
	wa[0] = 25.0; wa[1] = za[1]; wa[2] = 0.0;
	TeleportEntity(o, wp, wa, NULL_VECTOR);
	SetVariantString("!activator");
	AcceptEntityInput(o, "SetParent", z, o);
	g_observer = EntIndexToEntRef(o);
}

void RemoveObserver()
{
	int o = EntRefToEntIndex(g_observer);
	if (o > MaxClients && IsValidEntity(o)) AcceptEntityInput(o, "Kill");
	g_observer = INVALID_ENT_REFERENCE;
}

// ---------------------------------------------------------------- hallucinations
static const char g_classVoice[10][] = { "", "scout", "sniper", "soldier", "demoman", "medic", "heavy", "pyro", "spy", "engineer" };
static const int g_helpCount[10] = { 0, 4, 3, 3, 3, 3, 3, 1, 3, 3 };

// move_x / move_y pose-parameter slots per model (they differ between the class rigs)
int PoseX(int id)
{
	switch (id)
	{
		case 1, 2, 6: return 4;
		case 100: return 3;
		case 101: return 2;
	}
	return 5;
}

int PoseY(int id)
{
	switch (id)
	{
		case 1, 2, 6: return 5;
		case 100: return 2;
		case 101: return 3;
	}
	return 4;
}

void HelpLine(int id, char[] out, int len)
{
	if (id == 100) { Format(out, len, "vo/custom/mercenary_helpme0%d.wav", GetRandomInt(1, 3)); return; }
	if (id == 101) { Format(out, len, "vo/custom/civilian_helpme0%d.wav", GetRandomInt(1, 3)); return; }
	if (id < 1 || id > 9) id = GetRandomInt(1, 9);
	Format(out, len, "vo/%s_helpme0%d.mp3", g_classVoice[id], GetRandomInt(1, g_helpCount[id]));
}

void PrecacheHelpLines(bool cc)
{
	char snd[PLATFORM_MAX_PATH];
	for (int id = 1; id <= 9; id++)
		for (int k = 1; k <= g_helpCount[id]; k++)
		{
			Format(snd, sizeof(snd), "vo/%s_helpme0%d.mp3", g_classVoice[id], k);
			PrecacheSound(snd, true);
		}
	if (cc)
		for (int k = 1; k <= 3; k++)
		{
			Format(snd, sizeof(snd), "vo/custom/mercenary_helpme0%d.wav", k); PrecacheSound(snd, true);
			Format(snd, sizeof(snd), "vo/custom/civilian_helpme0%d.wav", k); PrecacheSound(snd, true);
		}
}

int HalluEnt(int i)
{
	int e = EntRefToEntIndex(g_h[i].ref);
	return (e > MaxClients && IsValidEntity(e)) ? e : -1;
}

void RemoveHallu(int i)
{
	int e = HalluEnt(i);
	if (e != -1) AcceptEntityInput(e, "Kill");
	g_h[i].ref = INVALID_ENT_REFERENCE;
}

void RemoveAllHallu()
{
	for (int i = 0; i < MAX_HALLU; i++) if (g_h[i].ref != INVALID_ENT_REFERENCE) RemoveHallu(i);
}

bool SeesSpot(int c, const float spot[3])
{
	float eye[3], pt[3];
	GetClientEyePosition(c, eye);
	pt = spot; pt[2] += 48.0;
	TR_TraceRayFilter(eye, pt, MASK_VISIBLE, RayType_EndPoint, TraceFilterNoPlayers, -1);
	return !TR_DidHit() || TR_GetFraction() > 0.98;
}

// a hallucination of `name` (or a stranger) in team `team`'s colour, where a human can see it
void SpawnHallucination(int team, const char[] name)
{
	if (!g_cvHallu.BoolValue || g_crumbCount == 0) return;
	int active = 0, slot = -1;
	for (int i = 0; i < MAX_HALLU; i++)
	{
		if (HalluEnt(i) != -1) active++;
		else if (slot == -1) slot = i;
	}
	if (slot == -1 || active >= g_cvHalluMax.IntValue) return;

	// whose body: a player of that name wears their own class (or custom model); else a stranger
	int id = 0;
	char model[PLATFORM_MAX_PATH], cn[MAX_NAME_LENGTH];
	model[0] = 0;
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsClientInGame(c) || c == g_fake) continue;
		GetClientName(c, cn, sizeof(cn));
		if (!StrEqual(cn, name)) continue;
		id = GetEntProp(c, Prop_Send, "m_iClass");
		if (HasEntProp(c, Prop_Send, "m_iszCustomModel")) GetEntPropString(c, Prop_Send, "m_iszCustomModel", model, sizeof(model));
		if (StrContains(model, "mercenary") != -1) id = 100;
		else if (StrContains(model, "civilian") != -1) id = 101;
		if (GetClientTeam(c) >= 2) team = GetClientTeam(c);
		break;
	}
	if (id < 1 || (id > 9 && id < 100)) id = RandomModelId();
	if (!model[0] || !IsModelPrecached(model)) ModelFor(id, model, sizeof(model));
	int skin = team == 3 ? 1 : (team == 2 ? 0 : GetRandomInt(0, 1));

	// somewhere a living human can see it, not too close
	int targets[MAXPLAYERS + 1], nt = 0;
	for (int c = 1; c <= MaxClients; c++) if (IsHuman(c) && IsPlayerAlive(c)) targets[nt++] = c;
	if (nt == 0) return;
	int target = targets[GetRandomInt(0, nt - 1)];
	float to[3], pos[3];
	GetClientAbsOrigin(target, to);
	bool found = false;
	for (int tries = 0; tries < 200 && !found; tries++)
	{
		int k = GetRandomInt(0, g_crumbCount - 1);
		float d = GetVectorDistance(g_crumbs[k], to);
		if (d < 450.0 || d > 1400.0 || InKeepOut(g_crumbs[k]) || !LevelOK(g_crumbs[k])) continue;
		if (!SeesSpot(target, g_crumbs[k])) continue;
		pos = g_crumbs[k];
		found = true;
	}
	if (!found) return;

	bool walking = GetRandomFloat(0.0, 1.0) < g_cvHalluWalk.FloatValue;
	char anim[24];
	strcopy(anim, sizeof(anim), walking ? "run_MELEE" : (GetRandomInt(0, 1) ? "stand_MELEE" : "stand_LOSER"));
	int e = CreateEntityByName("prop_dynamic_override");
	if (e == -1) return;
	DispatchKeyValue(e, "model", model);
	DispatchKeyValue(e, "solid", "0");
	DispatchKeyValue(e, "DefaultAnim", anim);
	DispatchSpawn(e);
	SetEntProp(e, Prop_Send, "m_nSkin", skin);
	SetEntProp(e, Prop_Send, "m_CollisionGroup", 1);
	SetVariantString(anim);
	AcceptEntityInput(e, "SetAnimation");
	// neutral aim; full forward on move_x when walking
	SetEntPropFloat(e, Prop_Send, "m_flPoseParameter", 0.5, 0);
	SetEntPropFloat(e, Prop_Send, "m_flPoseParameter", 0.5, 1);
	SetEntPropFloat(e, Prop_Send, "m_flPoseParameter", walking ? 1.0 : 0.5, PoseX(id));
	SetEntPropFloat(e, Prop_Send, "m_flPoseParameter", 0.5, PoseY(id));
	float ang[3];
	ang[1] = GetRandomFloat(0.0, 360.0);
	TeleportEntity(e, pos, ang, NULL_VECTOR);

	g_h[slot].ref = EntIndexToEntRef(e);
	g_h[slot].id = id;
	g_h[slot].skin = skin;
	g_h[slot].walking = walking;
	GetAngleVectors(ang, g_h[slot].dir, NULL_VECTOR, NULL_VECTOR);
	g_h[slot].dir[2] = 0.0;
	float now = GetGameTime();
	g_h[slot].expire = now + GetRandomFloat(10.0, 22.0);
	g_h[slot].nextCall = now + GetRandomFloat(0.5, 2.5);
	strcopy(g_h[slot].model, PLATFORM_MAX_PATH, model);
	Dbg("hallucination of %s (%s, %s) %.0f units from %N", name, model, walking ? "walking" : "idle", GetVectorDistance(pos, to), target);
}

void StopWalking(int i, int e)
{
	g_h[i].walking = false;
	SetVariantString("stand_MELEE");
	AcceptEntityInput(e, "SetAnimation");
	DispatchKeyValue(e, "DefaultAnim", "stand_MELEE");
	SetEntPropFloat(e, Prop_Send, "m_flPoseParameter", 0.5, PoseX(g_h[i].id));
}

void HalluFrame()
{
	float now = GetGameTime(), dt = GetTickInterval();
	bool check = (++g_halluTick % 6 == 0);
	for (int i = 0; i < MAX_HALLU; i++)
	{
		if (g_h[i].ref == INVALID_ENT_REFERENCE) continue;
		int e = HalluEnt(i);
		if (e == -1) { g_h[i].ref = INVALID_ENT_REFERENCE; continue; }
		if (now >= g_h[i].expire) { RemoveHallu(i); continue; }
		float pos[3];
		GetEntPropVector(e, Prop_Data, "m_vecAbsOrigin", pos);

		if (g_h[i].walking)
		{
			// walk on: follow the floor, stop at walls, ledges and death barriers
			float next[3], top[3], down[3], ahead[3];
			for (int k = 0; k < 3; k++) next[k] = pos[k] + g_h[i].dir[k] * 220.0 * dt;
			top = pos; top[2] += 36.0;
			for (int k = 0; k < 3; k++) ahead[k] = top[k] + g_h[i].dir[k] * 24.0;
			TR_TraceRayFilter(top, ahead, MASK_PLAYERSOLID, RayType_EndPoint, TraceFilterNoPlayers, e);
			if (TR_DidHit()) { StopWalking(i, e); continue; }
			top = next; top[2] += 24.0;
			down = next; down[2] -= 48.0;
			TR_TraceRayFilter(top, down, MASK_PLAYERSOLID, RayType_EndPoint, TraceFilterNoPlayers, e);
			if (!TR_DidHit()) { StopWalking(i, e); continue; }
			TR_GetEndPosition(next);
			if (InKeepOut(next)) { StopWalking(i, e); continue; }
			TeleportEntity(e, next, NULL_VECTOR, NULL_VECTOR);
			pos = next;
		}
		if (!check) continue;

		if (g_cvHalluCalls.BoolValue && now >= g_h[i].nextCall)
		{
			char snd[PLATFORM_MAX_PATH];
			HelpLine(g_h[i].id, snd, sizeof(snd));
			EmitSoundToAll(snd, e, SNDCHAN_VOICE, SNDLEVEL_TRAIN, SND_NOFLAGS, 0.9, GetRandomInt(70, 100));
			g_h[i].nextCall = now + GetRandomFloat(4.0, 9.0);
		}

		// approached: it vanishes, or turns on them
		float near = 999999.0, o[3];
		for (int c = 1; c <= MaxClients; c++)
		{
			if (!IsHuman(c) || !IsPlayerAlive(c)) continue;
			GetClientAbsOrigin(c, o);
			float d = GetVectorDistance(o, pos);
			if (d < near) near = d;
		}
		if (near > 200.0) continue;
		char model[PLATFORM_MAX_PATH];
		strcopy(model, sizeof(model), g_h[i].model);
		int skin = g_h[i].skin;
		RemoveHallu(i);
		if (GetRandomFloat(0.0, 1.0) >= g_cvHalluTurn.FloatValue || !g_cvEnabled.BoolValue)
		{
			EmitAmbientSound(g_flesh[GetRandomInt(0, sizeof(g_flesh) - 1)], pos, SOUND_FROM_WORLD, SNDLEVEL_NORMAL, SND_NOFLAGS, 0.7, GetRandomInt(70, 90));
			continue;
		}
		if (g_leadupActive && MainSlot() == -1 && GetRandomFloat(0.0, 1.0) < g_cvHalluBecomeMain.FloatValue)
		{
			StopLeadup();
			SpawnBlight(pos, true, "", -1);
			LogMessage("a hallucination became the Serverblight");
		}
		else
		{
			int slot = SpawnBlight(pos, false, model, skin);
			if (slot != -1)
			{
				int z = BlightEnt(slot);
				if (z != -1) ScreamChorus(z, 1, 1.0);
				if (g_cvDiscordRelayCopies.BoolValue) Discord("A familiar face turned on them.");
			}
		}
	}
}

// ---------------------------------------------------------------- the amalgam
void PickDeathAnim(int id, char[] out, int len)
{
	// every model has the primary_death_* set and taunt_laugh; Civilian (101) has no dieviolent,
	// Pyro (7) has no death_burning
	static const char anims[][] = { "dieviolent", "primary_death_headshot", "primary_death_backstab", "primary_death_burning", "dieviolent", "taunt_laugh" };
	for (int tries = 0; tries < 8; tries++)
	{
		int a = GetRandomInt(0, sizeof(anims) - 1);
		if (id == 101 && StrEqual(anims[a], "dieviolent")) continue;
		if (id == 7 && StrEqual(anims[a], "primary_death_burning")) continue;
		strcopy(out, len, anims[a]);
		return;
	}
	strcopy(out, len, "primary_death_headshot");
}

// one body of the mass: feet sunk into the core, body sprawling outward along `dir`
int MakeBallPart(int hub, int id, const float dir[3], float inset)
{
	char model[PLATFORM_MAX_PATH], anim[48];
	ModelFor(id, model, sizeof(model));
	PickDeathAnim(id, anim, sizeof(anim));
	int p = CreateEntityByName("prop_dynamic_override");
	if (p == -1) return -1;
	DispatchKeyValue(p, "model", model);
	DispatchKeyValue(p, "solid", "0");
	DispatchKeyValue(p, "disableshadows", "1");
	DispatchKeyValue(p, "DefaultAnim", anim);   // replays when it finishes: the struggle loops
	DispatchSpawn(p);
	SetEntProp(p, Prop_Send, "m_nSkin", RandomSkin(id));
	SetEntProp(p, Prop_Send, "m_CollisionGroup", 1);
	float partScale = GetRandomFloat(0.55, 0.9) * g_cvScale.FloatValue;
	SetEntPropFloat(p, Prop_Send, "m_flModelScale", partScale);

	float ho[3];
	GetEntPropVector(hub, Prop_Data, "m_vecAbsOrigin", ho);
	TeleportEntity(p, ho, NULL_VECTOR, NULL_VECTOR);
	SetVariantString("!activator");
	AcceptEntityInput(p, "SetParent", hub, p);
	// local to the hub: a body's up axis is `dir` (angles of dir, pitched 90 down), spun about it
	float lo[3], la[3];
	for (int k = 0; k < 3; k++) lo[k] = -dir[k] * inset;
	GetVectorAngles(dir, la);
	la[0] += 90.0;
	la[2] = GetRandomFloat(-180.0, 180.0);
	SetEntPropVector(p, Prop_Send, "m_vecOrigin", lo);
	SetEntPropVector(p, Prop_Send, "m_angRotation", la);

	SetVariantString(anim);
	AcceptEntityInput(p, "SetAnimation");
	// sequence 0 is the reference (T) pose: if the chosen animation did not take, try the others
	if (GetEntProp(p, Prop_Send, "m_nSequence") == 0)
	{
		static const char fallback[][] = { "primary_death_headshot", "primary_death_backstab", "taunt_laugh", "dieviolent", "primary_death_burning", "stand_LOSER", "crouch_LOSER" };
		for (int f = 0; f < sizeof(fallback) && GetEntProp(p, Prop_Send, "m_nSequence") == 0; f++)
		{
			SetVariantString(fallback[f]);
			AcceptEntityInput(p, "SetAnimation");
			if (GetEntProp(p, Prop_Send, "m_nSequence") != 0) DispatchKeyValue(p, "DefaultAnim", fallback[f]);
		}
		if (GetEntProp(p, Prop_Send, "m_nSequence") == 0) Dbg("fused body %s stayed in the reference pose", model);
	}
	float rate = GetRandomFloat(0.0, 1.0) < g_cvFrozenShare.FloatValue ? 0.0 : GetRandomFloat(0.15, 0.8);
	SetEntPropFloat(p, Prop_Send, "m_flCycle", GetRandomFloat(0.2, 0.95));
	SetEntPropFloat(p, Prop_Send, "m_flPlaybackRate", rate);
	if (g_partCount < MAX_PARTS)
	{
		g_parts[g_partCount] = EntIndexToEntRef(p);
		g_partRate[g_partCount] = rate;
		g_partScale[g_partCount] = partScale;
		g_partCount++;
	}
	return p;
}

// The mass: an invisible hub at the core's centre, parented to the (invisible) skeleton that
// walks; every body is parented to the hub, and OnGameFrame turns the hub so the mass rolls.
void BuildBall(int z)
{
	float scale = g_cvScale.FloatValue;
	g_ballRadius = g_cvBallRadius.FloatValue * scale;
	int hub = CreateEntityByName("prop_dynamic_override");
	if (hub == -1) return;
	DispatchKeyValue(hub, "model", "models/bots/skeleton_sniper/skeleton_sniper.mdl");
	DispatchKeyValue(hub, "solid", "0");
	DispatchKeyValue(hub, "disableshadows", "1");
	DispatchSpawn(hub);
	SetEntityRenderMode(hub, RENDER_TRANSCOLOR);   // invisible but still networked (EF_NODRAW can stop transmission)
	SetEntityRenderColor(hub, 255, 255, 255, 0);
	float zo[3];
	GetEntPropVector(z, Prop_Send, "m_vecOrigin", zo);
	zo[2] += g_ballRadius + 8.0 * scale;
	TeleportEntity(hub, zo, NULL_VECTOR, NULL_VECTOR);
	SetVariantString("!activator");
	AcceptEntityInput(hub, "SetParent", z, hub);
	float lo[3];
	lo[2] = g_ballRadius + 8.0 * scale;
	SetEntPropVector(hub, Prop_Send, "m_vecOrigin", lo);
	g_hub = EntIndexToEntRef(hub);
	g_rollAngle = 0.0;
	g_tumble = GetRandomFloat(0.0, 360.0);
	GetEntPropVector(z, Prop_Send, "m_vecOrigin", g_hubLast);

	// directions spread evenly over a sphere (golden spiral), jittered, so bodies point every way
	int n = g_cvFused.IntValue;
	if (n > MAX_PARTS) n = MAX_PARTS;
	int ccWant = CCActive() ? g_cvTf2ccBodies.IntValue : 0;
	// a shuffled class list so the mass mixes as many classes as it has bodies
	int ids[11];
	int total = 0;
	for (int c = 1; c <= 9; c++) ids[total++] = c;
	if (CCActive()) { ids[total++] = 100; ids[total++] = 101; }
	for (int i = total - 1; i > 0; i--) { int j = GetRandomInt(0, i), t = ids[i]; ids[i] = ids[j]; ids[j] = t; }
	for (int e = 0; e < n; e++)
	{
		float y = 1.0 - (float(e) + 0.5) * 2.0 / float(n);
		float r = SquareRoot(1.0 - y * y);
		float th = float(e) * 2.39996 + GetRandomFloat(-0.3, 0.3);
		float dir[3];
		dir[0] = Cosine(th) * r; dir[1] = Sine(th) * r; dir[2] = y;
		NormalizeVector(dir, dir);
		int id = e < ccWant ? 100 + GetRandomInt(0, 1) : ids[e % total];
		MakeBallPart(hub, id, dir, GetRandomFloat(0.15, 0.45) * g_ballRadius);
	}
}

// roll the mass with the skeleton's movement (its yaw faces where it walks, so rolling is a
// pitch turn of the hub) and keep it churning when it stands still
public void OnGameFrame()
{
	HubFrame();
	HalluFrame();
}

void HubFrame()
{
	int hub = EntRefToEntIndex(g_hub);
	if (hub <= MaxClients || !IsValidEntity(hub)) return;
	int slot = MainSlot();
	if (slot == -1) return;
	int z = BlightEnt(slot);
	float p[3];
	GetEntPropVector(z, Prop_Send, "m_vecOrigin", p);
	float dx = p[0] - g_hubLast[0], dy = p[1] - g_hubLast[1];
	float moved = SquareRoot(dx * dx + dy * dy);
	g_hubLast = p;
	float dt = GetTickInterval();
	if (moved < 40.0 && g_ballRadius > 1.0)
		g_rollAngle += moved / g_ballRadius * 57.2958 * g_cvBallRoll.FloatValue;
	g_tumble += g_cvBallTumble.FloatValue * dt;
	float la[3];
	la[0] = g_rollAngle + 12.0 * Sine(g_tumble * 0.0349);
	la[1] = g_tumble;
	la[2] = 20.0 * Sine(g_tumble * 0.0523);
	SetEntPropVector(hub, Prop_Send, "m_angRotation", la);
}

// every 0.5 s: keep the writhing loops going and make the bodies spasm
void TwitchParts()
{
	if (!g_cvTwitch.BoolValue) return;
	for (int i = 0; i < g_partCount; i++)
	{
		int p = EntRefToEntIndex(g_parts[i]);
		if (p <= MaxClients || !IsValidEntity(p)) continue;
		float cyc = GetEntPropFloat(p, Prop_Send, "m_flCycle");
		float rate = g_partRate[i];
		if (rate > 0.0 && cyc > 0.95) cyc = GetRandomFloat(0.05, 0.4);          // loop the struggle
		int roll = GetRandomInt(0, 19);
		if (roll == 0) cyc = GetRandomFloat(0.1, 1.0);                            // spasm to another frame
		else if (rate == 0.0 && roll <= 2) cyc += GetRandomFloat(-0.06, 0.06);   // frozen bodies jolt
		if (cyc < 0.0) cyc = 0.0;
		if (cyc > 1.0) cyc = 1.0;
		SetEntPropFloat(p, Prop_Send, "m_flCycle", cyc);
		SetEntPropFloat(p, Prop_Send, "m_flPlaybackRate", rate);
		if (g_cvContort.BoolValue && GetRandomInt(0, 4) == 0)
			SetEntPropFloat(p, Prop_Send, "m_flModelScale", g_partScale[i] * GetRandomFloat(0.82, 1.25));
	}
}

void RemoveParts()
{
	int hub = EntRefToEntIndex(g_hub);
	g_hub = INVALID_ENT_REFERENCE;
	for (int i = 0; i < g_partCount; i++)
	{
		int p = EntRefToEntIndex(g_parts[i]);
		if (p > MaxClients && IsValidEntity(p)) AcceptEntityInput(p, "Kill");
	}
	g_partCount = 0;
	if (hub > MaxClients && IsValidEntity(hub)) AcceptEntityInput(hub, "Kill");
}

// ---------------------------------------------------------------- removal and think
void ScreamChorus(int ent, int layers, float vol)
{
	int lvl = g_cvScreamLevel.IntValue;
	for (int l = 0; l < layers; l++)
	{
		int pitch = GetRandomInt(g_cvScreamPitchMin.IntValue, g_cvScreamPitchMax.IntValue);
		char snd[PLATFORM_MAX_PATH];
		PickScream(snd, sizeof(snd));
		EmitSoundToAll(snd, ent, SNDCHAN_AUTO, lvl, SND_NOFLAGS, vol, pitch);
	}
}

void RemoveBlight(int slot, bool scream)
{
	int z = BlightEnt(slot);
	if (z != -1)
	{
		if (scream && g_cvDeathScream.BoolValue)
		{
			float p[3];
			GetEntPropVector(z, Prop_Send, "m_vecOrigin", p);
			p[2] += 50.0;
			int n = g_b[slot].main ? 3 : 1;
			for (int l = 0; l < n; l++)
			{
				char snd[PLATFORM_MAX_PATH];
				PickScream(snd, sizeof(snd));
				EmitAmbientSound(snd, p, SOUND_FROM_WORLD, g_cvScreamLevel.IntValue, SND_NOFLAGS, 1.0, GetRandomInt(45, 70));
			}
		}
		if (g_b[slot].main) { RemoveParts(); RemoveObserver(); }
		// tf_zombie's UpdateOnRemove sends BreakModel (skeleton gibs) synchronously; block it
		g_blockBreak = g_cvNoGibs.BoolValue;
		AcceptEntityInput(z, "Kill");
		g_blockBreak = false;
	}
	g_b[slot].ref = INVALID_ENT_REFERENCE;
	g_b[slot].main = false;
	if (CountBlights(false) == 0)
		CreateTimer(5.0, T_KickFake, _, TIMER_FLAG_NO_MAPCHANGE);   // keep the name a moment for late kills
}

void RemoveAll(bool scream)
{
	for (int i = 0; i < MAX_BLIGHT; i++)
		if (g_b[i].ref != INVALID_ENT_REFERENCE) RemoveBlight(i, scream);
	delete g_thinkTimer;
}

public Action UM_BreakModel(UserMsg msg_id, BfRead msg, const int[] players, int playersNum, bool reliable, bool init)
{
	return g_blockBreak ? Plugin_Handled : Plugin_Continue;
}

public Action T_KickFake(Handle t)
{
	if (CountBlights(false) == 0) KickFake();
	return Plugin_Stop;
}

public Action T_Think(Handle t)
{
	if (!g_cvEnabled.BoolValue) { g_thinkTimer = null; RemoveAll(false); return Plugin_Stop; }
	float now = GetGameTime();
	bool any = false, twitch = (++g_thinkTick % 5 == 0);
	for (int i = 0; i < MAX_BLIGHT; i++)
	{
		int z = BlightEnt(i);
		if (z == -1) { g_b[i].ref = INVALID_ENT_REFERENCE; continue; }
		any = true;
		if (g_b[i].dying) continue;
		// class models have no ACT_TRANSITION: the spawn animation fell back to sequence 0, whose
		// cycle never advances, so the spawn behaviour would wait forever. Mark it finished; the
		// attack behaviour then starts its run activity on this model.
		if (now - g_b[i].spawnedAt < 6.0 && GetEntProp(z, Prop_Send, "m_nSequence") == 0)
			SetEntProp(z, Prop_Data, "m_bSequenceFinished", 1);
		float p[3];
		GetEntPropVector(z, Prop_Send, "m_vecOrigin", p);

		// spawn rooms are off limits: walk it back out to where it last was outside one
		if (g_roomCount > 0 || g_hurtCount > 0)
		{
			if (InKeepOut(p))
			{
				float zero[3];
				TeleportEntity(z, g_b[i].outside, NULL_VECTOR, zero);
				p = g_b[i].outside;
				g_b[i].lastPos = p;
			}
			else g_b[i].outside = p;
		}

		// stuck watchdog: no real progress for 15 s while someone is alive -> a reachable hidden spot
		if (GetVectorDistance(p, g_b[i].anchor) > 96.0) { g_b[i].anchor = p; g_b[i].anchorTime = now; }
		else if (now - g_b[i].anchorTime > 15.0 && g_cvStuckRelocate.BoolValue)
		{
			float np[3];
			g_b[i].anchorTime = now;
			if (FindHiddenSpot(np, true) && GetVectorDistance(np, p) > 200.0)
			{
				float zero[3];
				TeleportEntity(z, np, NULL_VECTOR, zero);
				g_b[i].lastPos = np; g_b[i].anchor = np; g_b[i].outside = np;
				Dbg("%s made no progress for 15s: moved to %.0f %.0f %.0f", g_b[i].main ? "main body" : "copy", np[0], np[1], np[2]);
				continue;
			}
		}

		// footfalls (main body only: the copies are ordinary-sized)
		float dx = p[0] - g_b[i].lastPos[0], dy = p[1] - g_b[i].lastPos[1];
		float moved = SquareRoot(dx * dx + dy * dy);
		g_b[i].lastPos = p;
		if (g_b[i].main && moved < 60.0)
		{
			g_b[i].stride += moved;
			if (g_b[i].stride >= g_cvFootstepStride.FloatValue)
			{
				g_b[i].stride = 0.0;
				if (g_cvFootsteps.BoolValue)
					EmitSoundToAll(g_footsteps[GetRandomInt(0, 1)], z, SNDCHAN_BODY, g_cvFootstepLevel.IntValue, SND_NOFLAGS, 1.0, GetRandomInt(95, 105));
			}
		}

		// screams: the main body a chorus, copies one voice half as often
		if (now >= g_b[i].nextScream)
		{
			float lo = g_cvScreamMin.FloatValue, hi = g_cvScreamMax.FloatValue;
			if (hi < lo) hi = lo;
			if (!g_b[i].main) { lo *= 2.0; hi *= 2.0; }
			g_b[i].nextScream = now + GetRandomFloat(lo, hi);
			if (g_cvScreams.BoolValue) ScreamChorus(z, g_b[i].main ? g_cvScreamLayers.IntValue : 1, g_b[i].main ? 1.0 : 0.8);
		}

		if (g_b[i].main && twitch) TwitchParts();
		if (!g_b[i].main && twitch && g_cvContort.BoolValue && GetRandomInt(0, 2) == 0 && HasEntProp(z, Prop_Send, "m_flHeadScale"))
			SetEntPropFloat(z, Prop_Send, "m_flHeadScale", GetRandomFloat(0.0, 1.0) < 0.5 ? GetRandomFloat(0.45, 0.85) : GetRandomFloat(1.3, 2.2));

		if (now >= g_b[i].despawnAt)
		{
			bool seen = VisibleToAnyone(p, z);
			if (!seen || now >= g_b[i].despawnAt + g_cvMaxLinger.FloatValue || CountHumans() == 0)
			{
				LogMessage("Serverblight %s left (%s)", g_b[i].main ? "main body" : "copy", seen ? "linger limit" : "unseen");
				if (g_b[i].main)
				{
					g_thinkTimer = null;
					EndEvent("it has gone... for now");
					return Plugin_Stop;
				}
				if (g_cvDiscordRelayCopies.BoolValue) Discord("A copy dissolved.");
				RemoveBlight(i, seen);
			}
		}
	}
	// keep the paranoia going while it hunts
	if (any && g_cvHuntBeats.BoolValue && now >= g_nextHuntBeat)
	{
		PlayAnyBeat();
		// closer to a human = more often: from hunt_beat_min..max when far down to beat_near_min
		float near = NearestHumanToBlights();
		float f = near / g_cvBeatNearDist.FloatValue;
		if (f > 1.0) f = 1.0;
		float lo = g_cvHuntBeatMin.FloatValue, hi = g_cvHuntBeatMax.FloatValue;
		if (hi < lo) hi = lo;
		float base = GetRandomFloat(lo, hi);
		float nearMin = g_cvBeatNearMin.FloatValue;
		g_nextHuntBeat = now + nearMin + (base - nearMin) * f * f;
		Dbg("next beat in %.1fs (nearest human %.0f)", g_nextHuntBeat - now, near);
	}
	if (CountBlights(false) == 0)
	{
		g_thinkTimer = null;
		if (g_eventActive && !g_leadupActive && g_endTimer == null) EndEvent("the last of it is gone");
		return Plugin_Stop;
	}
	return Plugin_Continue;
}

float NearestHumanToBlights()
{
	float best = 999999.0, o[3], p[3];
	for (int i = 0; i < MAX_BLIGHT; i++)
	{
		int z = BlightEnt(i);
		if (z == -1) continue;
		GetEntPropVector(z, Prop_Send, "m_vecOrigin", p);
		for (int c = 1; c <= MaxClients; c++)
		{
			if (!IsHuman(c) || !IsPlayerAlive(c)) continue;
			GetClientAbsOrigin(c, o);
			float d = GetVectorDistance(o, p);
			if (d < best) best = d;
		}
	}
	return best;
}

public void F_RemoveRef(int ref)
{
	int ent = EntRefToEntIndex(ref);
	int slot = ent > MaxClients ? SlotOf(ent) : -1;
	if (slot != -1) RemoveBlight(slot, true);
}

public Action OnBlightTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype, int &weapon, float damageForce[3], float damagePosition[3], int damagecustom)
{
	int slot = SlotOf(victim);
	if (slot == -1) return Plugin_Continue;
	if (g_b[slot].dying) return Plugin_Handled;
	// the skeleton kills itself (99999 from itself) when its locomotion is stuck
	if (attacker == victim || inflictor == victim)
	{
		if (g_cvStuckRelocate.BoolValue)
		{
			float pos[3];
			if (FindHiddenSpot(pos, true))
			{
				TeleportEntity(victim, pos, NULL_VECTOR, NULL_VECTOR);
				g_b[slot].lastPos = pos;
				Dbg("stuck: relocated");
				return Plugin_Handled;
			}
		}
		g_b[slot].dying = true;
		RequestFrame(F_RemoveRef, EntIndexToEntRef(victim));
		return Plugin_Handled;
	}
	// bodies don't hurt each other
	if (SlotOf(attacker) != -1 || SlotOf(inflictor) != -1) return Plugin_Handled;

	// resistant to ordinary hits; weak to melee, fire and crits; overwhelmed by excessive firepower
	float now = GetGameTime(), raw = damage;
	g_burstTimes[g_burstNext] = now;
	g_burstAmts[g_burstNext] = raw;
	g_burstNext = (g_burstNext + 1) % sizeof(g_burstTimes);
	float win = g_cvBurstWindow.FloatValue, sum = 0.0;
	for (int i = 0; i < sizeof(g_burstTimes); i++)
		if (g_burstTimes[i] > 0.0 && now - g_burstTimes[i] <= win) sum += g_burstAmts[i];
	bool overwhelmed = g_cvBurstDamage.FloatValue > 0.0 && sum >= g_cvBurstDamage.FloatValue;

	float mult = g_cvResist.FloatValue;
	bool weak = false;
	bool melee = attacker > 0 && attacker <= MaxClients && IsClientInGame(attacker) && weapon > MaxClients && weapon == GetPlayerWeaponSlot(attacker, 2);
	if (melee && g_cvWeakMelee.FloatValue > mult) { mult = g_cvWeakMelee.FloatValue; weak = true; }
	if ((damagetype & (DMG_BURN | (1 << 24))) && g_cvWeakFire.FloatValue > mult) { mult = g_cvWeakFire.FloatValue; weak = true; }   // 1<<24 = DMG_IGNITE
	if ((damagetype & DMG_ACID) && g_cvWeakCrit.FloatValue > mult) { mult = g_cvWeakCrit.FloatValue; weak = true; }               // DMG_ACID = TF crit
	if (overwhelmed && mult < 1.0) { mult = 1.0; weak = true; }
	damage = raw * mult;
	if (weak && g_cvWeakCue.BoolValue && now - g_lastCue > 2.5)
	{
		g_lastCue = now;
		ScreamChorus(victim, 1, 1.0);
	}

	int hp = GetEntProp(victim, Prop_Data, "m_iHealth");
	if (damage >= float(hp))
	{
		// die our way: no skeleton gibs or skeleton death, a scream instead
		g_b[slot].dying = true;
		int killer = (attacker > 0 && attacker <= MaxClients && IsClientInGame(attacker)) ? attacker : 0;
		LogMessage("Serverblight %s killed by %N", g_b[slot].main ? "main body" : "copy", killer);
		if (g_b[slot].main || g_cvDiscordRelayCopies.BoolValue)
		{
			char kn[64], ek[140];
			if (killer > 0) GetClientName(killer, kn, sizeof(kn)); else strcopy(kn, sizeof(kn), "something");
			if (SB_IsBlocked(kn)) strcopy(kn, sizeof(kn), "someone");
			DiscordEscape(kn, ek, sizeof(ek));
			Discord(g_b[slot].main ? ":boom: **SERVERBLIGHT WAS DESTROYED** by %s." : "A copy was destroyed by %s.", ek);
		}
		if (g_b[slot].main && g_cvEndOnDeath.BoolValue) ScheduleEnd("destroyed");
		RequestFrame(F_RemoveRef, EntIndexToEntRef(victim));
		return Plugin_Handled;
	}
	return Plugin_Changed;
}

public Action OnPlayerTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype, int &weapon, float damageForce[3], float damagePosition[3], int damagecustom)
{
	int slot = SlotOf(attacker);
	if (slot == -1) slot = SlotOf(inflictor);
	if (slot == -1) return Plugin_Continue;
	g_lastMonsterHit[victim] = GetGameTime();
	float d = g_b[slot].main ? g_cvDamage.FloatValue : g_cvCopyDamage.FloatValue;
	if (d > 0.0) { damage = d; return Plugin_Changed; }
	return Plugin_Continue;
}

// ---------------------------------------------------------------- killfeed and spreading
void EnsureFake()
{
	if (g_fake > 0 && IsClientInGame(g_fake)) return;
	char name[MAX_NAME_LENGTH];
	g_cvKillfeedName.GetString(name, sizeof(name));
	if (!name[0]) return;
	g_creatingFake = true;
	int c = CreateFakeClient(name);
	g_creatingFake = false;
	if (c <= 0) { LogMessage("no free slot for the killfeed client; kills will read as the skeleton"); return; }
	g_fake = c;
	Dbg("killfeed client %d", c);
}

void KickFake()
{
	if (g_fake > 0 && IsClientInGame(g_fake) && IsFakeClient(g_fake))
		KickClient(g_fake, "");
	g_fake = 0;
}

bool IsFakeName(Event ev)
{
	char name[MAX_NAME_LENGTH], want[MAX_NAME_LENGTH];
	ev.GetString("name", name, sizeof(name));
	g_cvKillfeedName.GetString(want, sizeof(want));
	return want[0] && StrEqual(name, want);
}

public Action Ev_MuteFake(Event ev, const char[] name, bool dontBroadcast)
{
	bool ours = g_creatingFake;
	if (!ours)
	{
		int c = GetClientOfUserId(ev.GetInt("userid"));
		ours = (c > 0 && c == g_fake) || (ev.GetInt("bot") != 0 && IsFakeName(ev));
	}
	if (ours) ev.BroadcastDisabled = true;
	return Plugin_Continue;
}

public Action Ev_MuteFakeTeam(Event ev, const char[] name, bool dontBroadcast)
{
	int c = GetClientOfUserId(ev.GetInt("userid"));
	if (c > 0 && c == g_fake) ev.BroadcastDisabled = true;
	return Plugin_Continue;
}

// a death to a trigger_hurt/point_hurt or a fatal fall during an event; when every human on a team
// has escaped like that within the window, the event ends
void NoteEscape(int victim, Event ev)
{
	// only once something is actually out: a pit or lava death during the lead-up is not an escape
	if (!g_cvEndOnEscape.BoolValue || !g_eventActive || CountBlights(false) == 0 || !IsHuman(victim)) return;
	if (ev.GetInt("attacker") == ev.GetInt("userid")) return;   // kill/explode binds don't count
	bool trigger = (ev.GetInt("damagebits") & DMG_FALL) != 0;
	int inf = ev.GetInt("inflictor_entindex");
	if (!trigger && inf > 0 && IsValidEntity(inf))
	{
		char cls[64];
		GetEntityClassname(inf, cls, sizeof(cls));
		trigger = StrEqual(cls, "trigger_hurt") || StrEqual(cls, "point_hurt");
	}
	if (!trigger) return;
	float now = GetGameTime();
	g_escapedAt[victim] = now;
	int humans = 0;
	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsHuman(c) || GetClientTeam(c) < 2) continue;
		humans++;
		if (c != victim && (g_escapedAt[c] <= 0.0 || now - g_escapedAt[c] > g_cvEscapeWindow.FloatValue)) return;
	}
	if (humans == 0) return;
	LogMessage("event: every human (%d) died to a death trigger within %.0fs", humans, g_cvEscapeWindow.FloatValue);
	ScheduleEnd("they escaped through death");
}

public Action Ev_PlayerDeath(Event ev, const char[] name, bool dontBroadcast)
{
	int victim = GetClientOfUserId(ev.GetInt("userid"));
	if (victim <= 0 || victim == g_fake) return Plugin_Continue;
	NoteEscape(victim, ev);
	int killerSlot = SlotOf(ev.GetInt("inflictor_entindex"));
	bool byMonster = killerSlot != -1 || (GetGameTime() - g_lastMonsterHit[victim] < 0.3 && ev.GetInt("attacker") == 0 && CountBlights(false) > 0);
	if (!byMonster) return Plugin_Continue;
	g_lastMonsterHit[victim] = 0.0;

	if (g_cvAssimilate.BoolValue && IsHuman(victim)) Assimilate(victim);
	{
		char vn[64], ev2[140];
		GetClientName(victim, vn, sizeof(vn));
		if (SB_IsBlocked(vn)) strcopy(vn, sizeof(vn), "someone");
		DiscordEscape(vn, ev2, sizeof(ev2));
		Discord(":drop_of_blood: SERVERBLIGHT took **%s**%s.", ev2, IsFakeClient(victim) ? " (bot)" : "");
	}
	if (g_cvEndOnLoneKill.BoolValue && IsHuman(victim) && CountHumans() == 1) ScheduleEnd("it took the last one");
	if (g_cvTakeBodies.BoolValue) CreateTimer(0.1, T_TakeBody, GetClientUserId(victim), TIMER_FLAG_NO_MAPCHANGE);
	bool killerIsMain = killerSlot != -1 && g_b[killerSlot].main;
	if (g_cvKillThanks.BoolValue)
	{
		int bodySlot = killerSlot != -1 ? killerSlot : MainSlot();
		int body = bodySlot != -1 ? BlightEnt(bodySlot) : -1;
		if (body != -1)
		{
			char snd[PLATFORM_MAX_PATH];
			if (CCActive() && GetRandomInt(0, 3) == 0) strcopy(snd, sizeof(snd), g_ccThanks[GetRandomInt(0, sizeof(g_ccThanks) - 1)]);
			else strcopy(snd, sizeof(snd), g_thanks[GetRandomInt(0, sizeof(g_thanks) - 1)]);
			EmitSoundToAll(snd, body, SNDCHAN_VOICE, g_cvScreamLevel.IntValue, SND_NOFLAGS, 1.0, GetRandomInt(g_cvThanksPitchMin.IntValue, g_cvThanksPitchMax.IntValue));
		}
	}
	if (g_cvCopies.BoolValue && (killerIsMain || g_cvCopyChain.BoolValue)) QueueCopy(victim);

	if (!g_cvKillfeed.BoolValue || g_fake <= 0 || !IsClientInGame(g_fake)) return Plugin_Continue;
	char icon[64];
	g_cvKillIcon.GetString(icon, sizeof(icon));
	ev.SetInt("attacker", GetClientUserId(g_fake));
	ev.SetInt("assister", -1);
	ev.SetInt("customkill", 0);          // TF_DMG_CUSTOM_SPELL_SKELETON would rename the killer to "Skeleton"
	ev.SetString("weapon", icon[0] ? icon : "skull");
	ev.SetString("weapon_logclassname", "serverblight");
	ev.SetInt("weaponid", 0);
	ev.SetInt("death_flags", ev.GetInt("death_flags") & ~(1 | 2 | 4 | 8));   // no domination/revenge flags
	Dbg("killfeed: %N credited to client %d (%s)", victim, g_fake, icon);
	return Plugin_Changed;
}

// the victim's class body rises where they died: their tf2cc custom model when they wear one
void QueueCopy(int victim)
{
	if (CountBlights(true) >= g_cvCopyMax.IntValue) return;
	char model[PLATFORM_MAX_PATH];
	model[0] = 0;
	if (HasEntProp(victim, Prop_Send, "m_iszCustomModel"))
		GetEntPropString(victim, Prop_Send, "m_iszCustomModel", model, sizeof(model));
	if (!model[0] || !IsModelPrecached(model))
	{
		int cls = GetEntProp(victim, Prop_Send, "m_iClass");
		if (cls < 1 || cls > 9) cls = GetRandomInt(1, 9);
		strcopy(model, sizeof(model), g_classModels[cls]);
	}
	int team = GetClientTeam(victim);
	int skin = team == 3 ? 1 : 0;
	if (g_cvUndeadSkins.BoolValue && StrContains(model, "/tf2cc/") == -1 && GetEntProp(victim, Prop_Send, "m_iClass") != 8 && GetRandomInt(0, 1))
		skin += 4;   // the undead version of their team skin
	float pos[3];
	GetClientAbsOrigin(victim, pos);
	DataPack dp;
	CreateDataTimer(g_cvCopyDelay.FloatValue, T_SpawnCopy, dp, TIMER_FLAG_NO_MAPCHANGE);
	dp.WriteFloat(pos[0]); dp.WriteFloat(pos[1]); dp.WriteFloat(pos[2]);
	dp.WriteCell(skin);
	dp.WriteString(model);
}

public Action T_SpawnCopy(Handle t, DataPack dp)
{
	if (!g_cvEnabled.BoolValue || CountBlights(true) >= g_cvCopyMax.IntValue) return Plugin_Stop;
	dp.Reset();
	float pos[3];
	pos[0] = dp.ReadFloat(); pos[1] = dp.ReadFloat(); pos[2] = dp.ReadFloat();
	int skin = dp.ReadCell();
	char model[PLATFORM_MAX_PATH];
	dp.ReadString(model, sizeof(model));
	// stand it on the floor where the victim fell
	float down[3];
	down = pos; down[2] -= 256.0;
	pos[2] += 16.0;
	TR_TraceRayFilter(pos, down, MASK_PLAYERSOLID, RayType_EndPoint, TraceFilterNoPlayers, -1);
	if (TR_DidHit()) TR_GetEndPosition(pos);
	int slot = SpawnBlight(pos, false, model, skin);
	if (slot != -1)
	{
		int z = BlightEnt(slot);
		if (z != -1) ScreamChorus(z, 1, 1.0);
		if (g_cvDiscordRelayCopies.BoolValue) Discord("Something rose where they fell. (%d cop%s out)", CountBlights(true), CountBlights(true) == 1 ? "y" : "ies");
	}
	return Plugin_Stop;
}

void Assimilate(int victim)
{
	char n[MAX_NAME_LENGTH];
	GetClientName(victim, n, sizeof(n));
	if (SB_IsBlocked(n)) return;
	for (int i = 0; i < g_takenCount; i++)
		if (StrEqual(g_taken[i], n)) return;
	int slot = g_takenCount < MAX_TAKEN ? g_takenCount++ : GetRandomInt(0, MAX_TAKEN - 1);
	strcopy(g_taken[slot], MAX_NAME_LENGTH, n);
	g_takenTeam[slot] = GetClientTeam(victim);
}

public Action T_TakeBody(Handle t, int userid)
{
	int c = GetClientOfUserId(userid);
	if (c <= 0 || !IsClientInGame(c) || IsPlayerAlive(c)) return Plugin_Stop;
	int rag = GetEntPropEnt(c, Prop_Send, "m_hRagdoll");
	if (rag > MaxClients && IsValidEntity(rag)) AcceptEntityInput(rag, "Kill");
	return Plugin_Stop;
}

// ---------------------------------------------------------------- sounds
public Action OnSound(int clients[MAXPLAYERS], int &numClients, char sample[PLATFORM_MAX_PATH], int &entity, int &channel, float &volume, int &level, int &pitch, int &flags, char soundEntry[PLATFORM_MAX_PATH], int &seed)
{
	if (!g_cvMuteSkeleton.BoolValue || entity <= MaxClients || SlotOf(entity) == -1) return Plugin_Continue;
	if (StrContains(sample, "skeleton", false) != -1 || StrContains(soundEntry, "skeleton", false) != -1)
		return Plugin_Stop;
	return Plugin_Continue;
}

// ---------------------------------------------------------------- objectives
// winning the round defeats it outright
public void Ev_RoundWin(Event ev, const char[] name, bool dontBroadcast)
{
	if (!g_cvEndOnRoundWin.BoolValue || !g_eventActive || CountBlights(false) == 0) return;
	int team = ev.GetInt("team");
	char why[64];
	FormatEx(why, sizeof(why), "defeated: %s won the round", team == 2 ? "RED" : (team == 3 ? "BLU" : "a team"));
	LogMessage("event: %s", why);
	EndEvent(why);
}

public void Ev_FlagEvent(Event ev, const char[] name, bool dontBroadcast)
{
	if (ev.GetInt("eventtype") == 2) CreateTimer(0.5, T_ObjectiveCheck, _, TIMER_FLAG_NO_MAPCHANGE);   // 2 = captured
}

public void Ev_PointCaptured(Event ev, const char[] name, bool dontBroadcast)
{
	CreateTimer(0.5, T_ObjectiveCheck, _, TIMER_FLAG_NO_MAPCHANGE);
}

// 0..1: the higher of a team's flag captures out of tf_flag_caps_per_round, or a team's share of
// the map's control points
float ObjectiveProgress()
{
	float best = 0.0;
	ConVar capsCv = FindConVar("tf_flag_caps_per_round");
	int capsNeeded = capsCv != null ? capsCv.IntValue : 0;
	if (capsNeeded > 0)
	{
		int e = -1;
		while ((e = FindEntityByClassname(e, "tf_team")) != -1)
		{
			int t = GetEntProp(e, Prop_Send, "m_iTeamNum");
			if (t < 2 || !HasEntProp(e, Prop_Send, "m_nFlagCaptures")) continue;
			float f = float(GetEntProp(e, Prop_Send, "m_nFlagCaptures")) / float(capsNeeded);
			if (f > best) best = f;
		}
	}
	int total = 0, owned[4];
	int e = -1;
	while ((e = FindEntityByClassname(e, "team_control_point")) != -1)
	{
		total++;
		int t = GetEntProp(e, Prop_Send, "m_iTeamNum");
		if (t >= 0 && t < 4) owned[t]++;
	}
	if (total > 0)
		for (int t = 2; t <= 3; t++)
		{
			float f = float(owned[t]) / float(total);
			if (f > best) best = f;
		}
	return best > 1.0 ? 1.0 : best;
}

public Action T_ObjectiveCheck(Handle t)
{
	if (!g_cvEnabled.BoolValue || !g_eventActive || MainSlot() == -1) return Plugin_Stop;
	int maxObj = g_cvObjClones.IntValue;
	if (maxObj <= 0) return Plugin_Stop;
	float progress = ObjectiveProgress();
	int want = RoundToFloor(progress * float(maxObj) + 0.0001);
	int spawned = 0;
	while (g_objClones < want)
	{
		g_objClones++;
		if (SpawnObjectiveClone()) spawned++;
	}
	if (spawned > 0)
	{
		LogMessage("event: objectives at %.0f%%, %d more clone%s (%d in all)", progress * 100.0, spawned, spawned == 1 ? "" : "s", g_objClones);
		Discord(":chart_with_upwards_trend: The closer they get to winning, the more of it there is. (%d more)", spawned);
	}
	return Plugin_Stop;
}

// a clone wearing a random player's class in their team colour, somewhere nobody can see
bool SpawnObjectiveClone()
{
	float pos[3];
	if (!FindHiddenSpot(pos, true)) return false;
	char model[PLATFORM_MAX_PATH];
	model[0] = 0;
	int skin = -1;
	int pool[MAXPLAYERS + 1], n = 0;
	for (int c = 1; c <= MaxClients; c++)
		if (IsClientInGame(c) && c != g_fake && GetClientTeam(c) >= 2) pool[n++] = c;
	if (n > 0)
	{
		int c = pool[GetRandomInt(0, n - 1)];
		if (HasEntProp(c, Prop_Send, "m_iszCustomModel")) GetEntPropString(c, Prop_Send, "m_iszCustomModel", model, sizeof(model));
		if (!model[0] || !IsModelPrecached(model))
		{
			int cls = GetEntProp(c, Prop_Send, "m_iClass");
			if (cls >= 1 && cls <= 9) strcopy(model, sizeof(model), g_classModels[cls]);
		}
		skin = GetClientTeam(c) == 3 ? 1 : 0;
	}
	int slot = SpawnBlight(pos, false, model, skin);
	if (slot == -1) return false;
	int z = BlightEnt(slot);
	if (z != -1) ScreamChorus(z, 1, 1.0);
	return true;
}

// ---------------------------------------------------------------- no easy way out
// while a body is out, humans can't kill/explode themselves or change team or class: they have
// to defeat it, jump into a death trigger, or outlast it
public Action Cmd_Escape(int client, const char[] command, int argc)
{
	if (!IsHuman(client) || !g_cvEnabled.BoolValue || CountBlights(false) == 0) return Plugin_Continue;
	bool suicide = StrEqual(command, "kill", false) || StrEqual(command, "explode", false);
	bool cls = StrEqual(command, "joinclass", false) || StrEqual(command, "join_class", false);
	if (suicide && !g_cvBlockSuicide.BoolValue) return Plugin_Continue;
	if (cls && !g_cvBlockClass.BoolValue) return Plugin_Continue;
	if (!suicide && !cls && !g_cvBlockTeam.BoolValue) return Plugin_Continue;
	// unassigned players still have to be able to join a team at all
	if (!suicide && !cls && GetClientTeam(client) < 2) return Plugin_Continue;
	PrintToChat(client, "\x07AA2222%s", suicide ? "It won't let you go that easily." : "You can't hide from it like that.");
	return Plugin_Handled;
}

// ---------------------------------------------------------------- commands
public Action Cmd_Spawn(int client, int args)
{
	if (!g_cvEnabled.BoolValue) { ReplyToCommand(client, "[Serverblight] sm_serverblight_enabled is 0"); return Plugin_Handled; }
	if (!MapAllowed()) { ReplyToCommand(client, "[Serverblight] not allowed on %s (sm_serverblight_maps)", g_mapName); return Plugin_Handled; }
	char mode[16] = "now";
	if (args >= 1) GetCmdArg(1, mode, sizeof(mode));
	bool copy = StrEqual(mode, "copy", false);
	if (!copy && MainSlot() != -1) { ReplyToCommand(client, "[Serverblight] it is already here"); return Plugin_Handled; }

	if (StrEqual(mode, "leadup", false))
	{
		if (g_leadupActive) { ReplyToCommand(client, "[Serverblight] a lead-up is already running"); return Plugin_Handled; }
		g_leadupRandom = false;
		StartEvent(true);
		ReplyToCommand(client, "[Serverblight] lead-up started (%d beats over ~%.0fs)", g_cvLeadupSteps.IntValue, g_cvLeadupTime.FloatValue);
		LogAction(client, -1, "\"%L\" started a Serverblight lead-up", client);
		return Plugin_Handled;
	}
	// always one of the farthest unseen spots from every human - never at or near the admin
	float pos[3];
	bool found = FindFarthestFromHumans(pos, g_cvSpawnHidden.BoolValue) || FindFarthestSpot(pos);
	if (!found) { ReplyToCommand(client, "[Serverblight] no spawn spot found (no nav mesh or recorded positions yet)"); return Plugin_Handled; }
	if (SpawnBlight(pos, !copy, "", -1) != -1)
	{
		if (!copy) g_lastEvent = GetGameTime();
		ReplyToCommand(client, "[Serverblight] %s spawned at %.0f %.0f %.0f (%.0f units from the nearest human)", copy ? "copy" : "main body", pos[0], pos[1], pos[2], NearestHumanDist(pos));
	}
	LogAction(client, -1, "\"%L\" spawned a Serverblight %s", client, copy ? "copy" : "main body");
	return Plugin_Handled;
}

public Action Cmd_Kill(int client, int args)
{
	bool had = CountBlights(false) > 0 || g_leadupActive;
	if (had) EndEvent("removed by an admin");
	else { StopLeadup(); RemoveAll(false); RestoreQuota(); g_eventActive = false; }
	ReplyToCommand(client, had ? "[Serverblight] removed" : "[Serverblight] nothing to remove");
	return Plugin_Handled;
}

public Action Cmd_Status(int client, int args)
{
	float now = GetGameTime();
	ReplyToCommand(client, "[Serverblight] tf2cc %s", !g_ccLoaded ? "not loaded" : (CCActive() ? "loaded: Mercenary/Civilian in use" : "loaded but disabled or its models are missing"));
	ReplyToCommand(client, "[Serverblight] kill switch %s", KillSwitchOn() ? "ON (sm_serverblightfuckon to clear)" : "off");
	ReplyToCommand(client, "[Serverblight] enabled %d, random %d, map %s allowed %d, humans %d (chance x%.2f), bots %d, discord %s", g_cvEnabled.IntValue, g_cvRandom.IntValue, g_mapName, MapAllowed(), CountHumans(), HumanChanceScale(CountHumans()), CountBots(),
		!g_cvDiscord.BoolValue ? "off" : (!RipAvailable() ? "no REST in Pawn" : (g_webhook[0] ? "on" : "no webhook")));
	for (int i = 0; i < MAX_BLIGHT; i++)
	{
		int z = BlightEnt(i);
		if (z == -1) continue;
		float p[3];
		char mdl[PLATFORM_MAX_PATH];
		GetEntPropVector(z, Prop_Send, "m_vecOrigin", p);
		GetEntPropString(z, Prop_Data, "m_ModelName", mdl, sizeof(mdl));
		ReplyToCommand(client, "  %s #%d %s at %.0f %.0f %.0f, hp %d, %.0fs old, leaves in %.0fs, seq %d cycle %.2f rate %.2f", g_b[i].main ? "MAIN" : "copy", z, mdl, p[0], p[1], p[2],
			GetEntProp(z, Prop_Data, "m_iHealth"), now - g_b[i].spawnedAt, g_b[i].despawnAt - now,
			GetEntProp(z, Prop_Send, "m_nSequence"), GetEntPropFloat(z, Prop_Send, "m_flCycle"), GetEntPropFloat(z, Prop_Send, "m_flPlaybackRate"));
	}
	ReplyToCommand(client, "  event %s, lead-up %s (beat %d/%d), fused parts %d, killfeed client %d, saved bot quota %d", g_eventActive ? "ACTIVE" : "idle", g_leadupActive ? "running" : "idle", g_leadupStep, g_leadupSteps, g_partCount, g_fake, g_savedQuota);
	float cd = g_cvCooldown.FloatValue - (now - g_lastEvent);
	ReplyToCommand(client, "  cooldown left %.0fs, nav areas %d, spawn spots %d, death barriers %d, spawn rooms %d, lines %d, echoes %d, taken %d", cd > 0.0 ? cd : 0.0, g_navAreas, g_crumbCount, g_hurtCount, g_roomCount, g_lineCount, g_echoCount, g_takenCount);
	return Plugin_Handled;
}

public Action Cmd_Off(int client, int args)
{
	char path[PLATFORM_MAX_PATH];
	KillSwitchPath(path, sizeof(path));
	File f = OpenFile(path, "w");
	bool wrote = f != null;
	if (f != null)
	{
		f.WriteLine("Serverblight disabled by %L. Delete this file or use sm_serverblightfuckon to re-enable.", client);
		delete f;
	}
	StopLeadup();
	g_cvEnabled.BoolValue = false;   // change hook removes every body and the killfeed client
	ReplyToCommand(client, "[Serverblight] disabled until sm_serverblightfuckon (persists across restarts)%s", wrote ? "" : " - WARNING: could not write the flag file, only disabled until restart");
	LogAction(client, -1, "\"%L\" disabled the Serverblight", client);
	return Plugin_Handled;
}

public Action Cmd_On(int client, int args)
{
	char path[PLATFORM_MAX_PATH];
	KillSwitchPath(path, sizeof(path));
	if (FileExists(path)) DeleteFile(path);
	g_cvEnabled.BoolValue = true;
	ReplyToCommand(client, "[Serverblight] enabled%s", FileExists(path) ? " - WARNING: could not delete the flag file, it will be off again after a restart" : "");
	LogAction(client, -1, "\"%L\" enabled the Serverblight", client);
	return Plugin_Handled;
}

public Action Cmd_ReloadLines(int client, int args)
{
	LoadLines();
	ReplyToCommand(client, "[Serverblight] %d lines loaded", g_lineCount);
	return Plugin_Handled;
}
