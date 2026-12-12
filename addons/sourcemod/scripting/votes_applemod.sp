#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <left4dhooks>
#include <multicolors>
#include <builtinvotes>

// 可选 native: l4d2_fix_team_shuffle_edi 导出, 用于在锁队 + novotes 期间拦截玩家投票
native bool L4D2_FixTeamShuffle_IsVoteBlocked();

#define MaxHealth               100
#define MENU_TIME               20
#define VOTE_TIME               20
#define L4D_TEAM_SPECTATE       1
#define L4D_TEAM_INFECTED       3	 // 感染者阵营(设置谁玩坦克只对感染者开放)
#define MAX_CAMPAIGN_LIMIT      64
#define READY_RESTART_MAP_DELAY 2

// 踢出/强制旁观 处罚投票(4 级菜单)
#define PUNISH_NONE        0	 // 未选择处罚方式
#define PUNISH_KICK        1	 // 踢出玩家
#define PUNISH_SPECTATE    2	 // 强制玩家旁观
#define REASON_OTHER_INDEX 6	 // 理由表里"其他"的下标(必须与 g_sVoteReasons 一致)
#define REASON_INPUT_MAX   10	 // 聊天框输入理由最多取前 10 个字符
#define REASON_INPUT_TIME  20.0	 // 等待聊天框输入理由的时长(秒)

// 过关检测相关
#define MAP_END_FLAG_TIME     20.0	// 过关事件标记的有效时长(秒), 到时自动失效, 防止状态残留
#define MAP_END_MIN_PLAY_TIME 20.0	// 地图/回合开始后多久内忽略过关事件(过滤开局过场动画的误报)

// 投票广播范围
enum VoteBroadcast
{
	VoteBroadcast_All,		// 全体玩家(含旁观)
	VoteBroadcast_NotSpec,	// 仅游戏中的玩家
	VoteBroadcast_Team,		// 仅投票发起者所在阵营
}

// 投票资格范围: 决定谁可以投票、用哪套门槛.
// 处罚投票按"发起者与目标的队伍关系"分圈, 与选择什么理由无关.
enum VoteScope
{
	VoteScope_Public,		// 公共事务: 沿用旧规则(全体有资格者, 未投票=反对, 51%)
	VoteScope_TeamOnly,		// 同队处罚: 目标所在队伍(排除目标), 60%/60% + 本队过半
	VoteScope_VictimTeam,	// 跨队处罚: 发起者所在队伍(排除目标), 50%/66.7%
}

enum voteType
{
	None,
	hp,
	alltalk,
	alltalk2,
	restartmap,
	kick,
	map,
	map2,
	forcespectate,
	forcedellobby,
	forcestartgame,
	settank,
	hud,
}

bool	 game_l4d2 = false;
Handle	 g_hVote = null;
// One immutable execution context, committed only when a vote is accepted.
enum struct VoteContext
{
    voteType type;
    int initiatorUserId;
    int targetUserId;
    int penaltySeconds;
    float requiredPercent;
    VoteScope scope;
    int eligibleTeam;
    int eligibleCount;
    float requiredQuorum;
    float requiredApproval;
    char targetName[MAX_NAME_LENGTH];
    char targetSteamId[32];
    char mapName[PLATFORM_MAX_PATH];
    char mapDisplay[MAX_NAME_LENGTH];
    char passText[128];
}
VoteContext g_ActiveVote;
bool g_bVoteBusy;
bool g_bMapEnding;
int g_iVoteGeneration;
Handle g_hActionTimer;
Handle g_hMapTimer;
Handle g_hCooldownTimer;
Handle g_hPenaltyTimer[MAXPLAYERS + 1];
bool g_bSpectateAttempted[MAXPLAYERS + 1];
int g_iSpectatePenaltyCounter[MAXPLAYERS + 1];
int g_votedelay;

// "设置谁玩坦克"投票选中的玩家: 他自己再发起 votessettank 时不用等投票冷却(见 TestVoteDelay)
int g_iVotedTankUserId = 0;
int g_iVotedTankClient = 0;	// 断线清理用的玩家索引(OnClientDisconnect 里 userid 可能已失效)

// 踢出/旁观 处罚菜单流程状态(每个玩家独立, 多人同时开菜单不会互相覆盖)
int	   g_iPunishAction[MAXPLAYERS + 1];			// 2级菜单选的处罚方式 PUNISH_*
int	   g_iPunishTargetUserId[MAXPLAYERS + 1];	// 3级菜单选的玩家 userid
Handle g_hReasonInputTimer[MAXPLAYERS + 1];		// 等待"其他"理由聊天输入的超时计时器

// 投票理由表: 下标顺序即菜单里的序号, REASON_OTHER_INDEX 那一项要求玩家在聊天框输入
char g_sVoteReasons[][] = {
	"开挂",
	"辱骂",
	"黑枪",
	"挂机",
	"毒瘤",
	"高延迟",
	"其他",
};

ConVar g_Cvar_Limits;
ConVar VotensHpED;
ConVar VotensAlltalkED;
ConVar VotensRestartmapED;
ConVar VotensMapED;
ConVar VotensMap2ED;
ConVar VotensED;
ConVar VotensKickED;
ConVar VotensForceSpectateED;
ConVar VotenForceDelLobby;
ConVar VotensForceStartGameED;
ConVar VotensSetTankED;
ConVar VotensHudED;
ConVar g_hCvarPlayerLimit;
ConVar g_hKickImmueAccess;
ConVar hforcespectate_penalty;
ConVar hvotedelay_time;
// 处罚投票门槛(同队/跨队分开)
ConVar g_hQuorumTeam, g_hApprovalTeam, g_hQuorumCross, g_hApprovalCross;
ConVar g_hPunishMinYes, g_hMinEligibleTeam, g_hMinEligibleCross;

int	 g_iCvarPlayerLimit;
float g_fLimit;
bool VotensHpE_D, VotensAlltalkE_D, VotensRestartmapE_D, VotensMapE_D, VotensMap2E_D;
bool g_bEnable, g_bVotensKickED, g_bVotensForceSpectateED, g_bVotenForceDelLobby, VotensForceStartGameE_D, VotensHudE_D, g_bVotensSetTankED;
char g_sKickImmueAccesslvl[16];
int	 iforcespectate_penalty;
int	 ivotedelay_time;
float g_fQuorumTeam = 0.60, g_fApprovalTeam = 0.60;
float g_fQuorumCross = 0.50, g_fApprovalCross = 0.6667;
int   g_iPunishMinYes = 3;
int   g_iMinEligibleTeam = 3;
int   g_iMinEligibleCross = 4;

int	 g_iCount;
char g_sMapinfo[MAX_CAMPAIGN_LIMIT][MAX_NAME_LENGTH];
char g_sMapname[MAX_CAMPAIGN_LIMIT][MAX_NAME_LENGTH];

// ====================================================
// 内置投票接管: 战役表 (votesmap / l4d2_callvote 转交用)
// ====================================================
// 顺序 == 游戏内战役菜单顺序 == 内置"更换战役"投票传过来的序号
// (L4D2 内置投票用"战役在菜单里的序号"而不是地图名, 见 AlliedMods Left 4 Voting 2).
// 每项存: 该战役第一章的地图名 + 菜单显示名(和 Command_VotemapsMenu 里的条目一致).
#define MAX_CAMPAIGN_TABLE	32
int  g_iCampaignTableCount = 0;
char g_sCampaignStart[MAX_CAMPAIGN_TABLE][MAX_NAME_LENGTH];
char g_sCampaignLabel[MAX_CAMPAIGN_TABLE][MAX_NAME_LENGTH];

int		MapRestartDelay;
Handle	MapCountdownTimer;
bool	isMapRestartPending = false;

// 地图是否已过关/正在过关(服务器即将切换下一关)
bool  isMapTransitioning = false;
float g_fRoundStartTime	 = 0.0;	   // 本回合/本地图开始时刻, 用于过滤开局过场动画的误报

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	EngineVersion test = GetEngineVersion();

	if (test == Engine_Left4Dead) game_l4d2 = false;
	else if (test == Engine_Left4Dead2) game_l4d2 = true;
	else
	{
		strcopy(error, err_max, "Plugin only supports Left 4 Dead 1 & 2.");
		return APLRes_SilentFailure;
	}

	MarkNativeAsOptional("L4D2_FixTeamShuffle_IsVoteBlocked");

	return APLRes_Success;
}

public Plugin myinfo =
{
	name		= "Votes AppleMod",
	author		= "apples1949",
	description = "Votes Commands (builtinvotes)",
	version		= "1.3.1",	//1.3.1: 4v4满人恢复处罚投票(同队最少3人/跨队最少4人; 同队3/3、跨队3/4); 1.3.0: 处罚投票分圈(同队60%/60%+本队过半, 跨队50%/66.7%), 未投票=弃权, 小模式人数不足关闭, 门槛ConVar化; 1.2.3: 踢人/强制旁观时被投票者没有投票权；新增 sm_votepass 管理员强制通过；开局提示改为"请通过!votes投票进行游戏投票"；1.2.2: 设置谁玩坦克的候选列表加入发起者自己；1.2.1: votesmap 兼容引擎 mission 代号 L4D2C5 / #L4D360UI_CampaignName_C5
	url			= "https://github.com/apples1949/l4dplugins"
};

public void OnPluginStart()
{
	RegConsoleCmd("voteshp", Command_VoteHp);
	RegConsoleCmd("votesalltalk", Command_VoteAlltalk);
	RegConsoleCmd("votesalltalk2", Command_VoteAlltalk2);
	RegConsoleCmd("votesrestartmap", Command_VoteRestartmap);
	RegConsoleCmd("votesmapsmenu", Command_VotemapsMenu);
	RegConsoleCmd("votesmaps2menu", Command_Votemaps2Menu);
	RegConsoleCmd("voteskick", Command_VotesKick);
	RegConsoleCmd("sm_votes", Command_Votes, "open vote menu");
	RegConsoleCmd("sm_callvote", Command_Votes, "open vote menu");
	RegConsoleCmd("sm_callvotes", Command_Votes, "open vote menu");
	RegConsoleCmd("votesforcespectate", Command_Votesforcespectate);
	RegConsoleCmd("votesforcedellobby", Command_Votesforcedellobby);
	RegConsoleCmd("votesforcestartgame", Command_Votesforcestartgame);
	RegConsoleCmd("voteshud", Command_VoteHud);
	RegConsoleCmd("votessettank", Command_VotesSetTank);
	RegConsoleCmd("votesmap", Command_VotesMap, "votesmap <地图名|战役序号|关键字> - 直接发起更换到指定地图的投票");
	RegAdminCmd("sm_restartmap", CommandRestartMap, ADMFLAG_CHANGEMAP, "sm_restartmap - changelevels to the current map");
	RegAdminCmd("sm_rs", CommandRestartMap, ADMFLAG_CHANGEMAP, "sm_restartmap - changelevels to the current map");
	// 管理员强制通过当前投票(generic 权限, 可用 admin_overrides.cfg 单独覆盖)
	RegAdminCmd("sm_votepass", Command_ForceVotePass, ADMFLAG_GENERIC, "sm_votepass - 强制通过当前正在进行的投票");

	//l4d2_callvote 用 LibraryExists("votes_applemod") 判断投票后端在不在, 不在就退回"已禁用"提示.
	RegPluginLibrary("votes_applemod");
	BuildCampaignTable();

	g_Cvar_Limits		   = CreateConVar("sm_votes_s", "0.51", "超过这个百分比才能投票通过", 0, true, 0.05, true, 1.0);
	VotensHpED			   = CreateConVar("l4d_VotenshpED", "1", "如果为1，则开启回血投票选项", FCVAR_NOTIFY);
	VotensAlltalkED		   = CreateConVar("l4d_VotensalltalkED", "1", "如果为1，则开启调整全体语音投票选项", FCVAR_NOTIFY);
	VotensRestartmapED	   = CreateConVar("l4d_VotensrestartmapED", "1", "如果为1，则开启重置当前地图选项", FCVAR_NOTIFY);
	VotensMapED			   = CreateConVar("l4d_VotensmapED", "1", "如果为1，则开启投票更换官图选项", FCVAR_NOTIFY);
	VotensMap2ED		   = CreateConVar("l4d_Votensmap2ED", "0", "如果为1，则开启投票更换三方图选项", FCVAR_NOTIFY);
	VotensED			   = CreateConVar("l4d_Votens", "1", "如果为0，则关闭此插件，反之开启", FCVAR_NOTIFY);
	VotensKickED		   = CreateConVar("l4d_VotesKickED", "1", "如果为1，则开启投票踢出玩家选项", FCVAR_NOTIFY);
	VotensForceSpectateED  = CreateConVar("l4d_VotesForceSpectateED", "1", "如果为1，则开启投票强制玩家旁观选项", FCVAR_NOTIFY);
	VotenForceDelLobby	   = CreateConVar("l4d_VotesForceDelLobby", "0", "如果为1,则开启投票删除大厅选项", FCVAR_NOTIFY);
	VotensForceStartGameED = CreateConVar("l4d_VotesForceStartGame", "0", "如果为1，则开启投票强制开始游戏选项", FCVAR_NOTIFY);
	VotensSetTankED		   = CreateConVar("l4d_VotesSetTank", "1", "如果为1，则开启投票设置谁玩坦克选项(仅感染者可见/可发起)", FCVAR_NOTIFY);
	VotensHudED			   = CreateConVar("l4d_VotensHudED", "1", "如果为1，则开启投票开关顶部HUD选项", FCVAR_NOTIFY);
	g_hCvarPlayerLimit	   = CreateConVar("sm_vote_player_limit", "2", "当有多少玩家才能启动插件", FCVAR_NOTIFY);
	g_hKickImmueAccess	   = CreateConVar("l4d_VotesKick_immue_access_flag", "z", "有这些标识的玩家不会被投票踢出以及强制旁观(无内容=所有人, -1:没有人)", FCVAR_NOTIFY);
	hforcespectate_penalty = CreateConVar("l4d_forcespectate_penalty", "10", "强制旁观多久才能重新加入队伍", FCVAR_NOTIFY);
	hvotedelay_time		   = CreateConVar("l4d_votedelay_time", "30", "多长时间才能发起新投票", FCVAR_NOTIFY);
	// 处罚投票门槛: 参与率=实际投票人数/有资格人数; 同意率=同意/实际投票
	g_hQuorumTeam		   = CreateConVar("sm_votes_team_quorum", "0.60", "同队处罚投票最低参与率", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_hApprovalTeam		   = CreateConVar("sm_votes_team_approval", "0.60", "同队处罚投票最低同意率", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_hQuorumCross		   = CreateConVar("sm_votes_cross_quorum", "0.50", "跨队处罚投票最低参与率", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_hApprovalCross	   = CreateConVar("sm_votes_cross_approval", "0.6667", "跨队处罚投票最低同意率", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_hPunishMinYes		   = CreateConVar("sm_votes_punish_min_yes", "3", "处罚投票最少同意票数(防止1~2人踢人)", FCVAR_NOTIFY, true, 1.0, true, 64.0);
	g_hMinEligibleTeam	   = CreateConVar("sm_votes_punish_min_eligible_team", "3", "同队处罚投票最少可投票人数, 低于则关闭(1v1~3v3默认关闭, 4v4满人=3人起可用)", FCVAR_NOTIFY, true, 0.0, true, 64.0);
	g_hMinEligibleCross	   = CreateConVar("sm_votes_punish_min_eligible_cross", "4", "跨队处罚投票最少可投票人数, 低于则关闭(1v1~3v3默认关闭, 4v4满人=4人起可用)", FCVAR_NOTIFY, true, 0.0, true, 64.0);

	HookEvent("round_start", event_Round_Start);
	HookEvent("map_transition", event_Map_Transition, EventHookMode_PostNoCopy);	   // 战役过关: 服务器即将切换下一关
	HookEvent("finale_win", event_Finale_Win, EventHookMode_PostNoCopy);		   // 终局过关: 即将进入下一关

	GetCvars();
	g_Cvar_Limits.AddChangeHook(ConVarChanged_Cvars);
	VotensHpED.AddChangeHook(ConVarChanged_Cvars);
	VotensAlltalkED.AddChangeHook(ConVarChanged_Cvars);
	VotensRestartmapED.AddChangeHook(ConVarChanged_Cvars);
	VotensMapED.AddChangeHook(ConVarChanged_Cvars);
	VotensMap2ED.AddChangeHook(ConVarChanged_Cvars);
	VotensED.AddChangeHook(ConVarChanged_Cvars);
	VotensKickED.AddChangeHook(ConVarChanged_Cvars);
	VotensForceSpectateED.AddChangeHook(ConVarChanged_Cvars);
	VotenForceDelLobby.AddChangeHook(ConVarChanged_Cvars);
	VotensForceStartGameED.AddChangeHook(ConVarChanged_Cvars);
	VotensSetTankED.AddChangeHook(ConVarChanged_Cvars);
	VotensHudED.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarPlayerLimit.AddChangeHook(ConVarChanged_Cvars);
	g_hKickImmueAccess.AddChangeHook(ConVarChanged_Cvars);
	hforcespectate_penalty.AddChangeHook(ConVarChanged_Cvars);
	hvotedelay_time.AddChangeHook(ConVarChanged_Cvars);
	g_hQuorumTeam.AddChangeHook(ConVarChanged_Cvars);
	g_hApprovalTeam.AddChangeHook(ConVarChanged_Cvars);
	g_hQuorumCross.AddChangeHook(ConVarChanged_Cvars);
	g_hApprovalCross.AddChangeHook(ConVarChanged_Cvars);
	g_hPunishMinYes.AddChangeHook(ConVarChanged_Cvars);
	g_hMinEligibleTeam.AddChangeHook(ConVarChanged_Cvars);
	g_hMinEligibleCross.AddChangeHook(ConVarChanged_Cvars);

	//AutoExecConfig(true, "votes_applemod");
}

public void ConVarChanged_Cvars(ConVar convar, const char[] oldValue, const char[] newValue)
{
	GetCvars();
}

void GetCvars()
{
	g_fLimit				= g_Cvar_Limits.FloatValue;
	g_iCvarPlayerLimit		= g_hCvarPlayerLimit.IntValue;
	VotensHpE_D				= VotensHpED.BoolValue;
	VotensAlltalkE_D		= VotensAlltalkED.BoolValue;
	VotensRestartmapE_D		= VotensRestartmapED.BoolValue;
	VotensMapE_D			= VotensMapED.BoolValue;
	VotensMap2E_D			= VotensMap2ED.BoolValue;
	g_bVotensKickED			= VotensKickED.BoolValue;
	g_bVotensForceSpectateED = VotensForceSpectateED.BoolValue;
	g_bVotenForceDelLobby	= VotenForceDelLobby.BoolValue;
	VotensForceStartGameE_D = VotensForceStartGameED.BoolValue;
	g_bVotensSetTankED		= VotensSetTankED.BoolValue;
	VotensHudE_D			= VotensHudED.BoolValue;
	g_bEnable				= VotensED.BoolValue;
	g_hKickImmueAccess.GetString(g_sKickImmueAccesslvl, sizeof(g_sKickImmueAccesslvl));
	iforcespectate_penalty = hforcespectate_penalty.IntValue;
	ivotedelay_time		   = hvotedelay_time.IntValue;
	g_fQuorumTeam		   = g_hQuorumTeam.FloatValue;
	g_fApprovalTeam		   = g_hApprovalTeam.FloatValue;
	g_fQuorumCross		   = g_hQuorumCross.FloatValue;
	g_fApprovalCross	   = g_hApprovalCross.FloatValue;
	g_iPunishMinYes		   = g_hPunishMinYes.IntValue;
	g_iMinEligibleTeam	   = g_hMinEligibleTeam.IntValue;
	g_iMinEligibleCross	   = g_hMinEligibleCross.IntValue;
}

// 判断对局是否已开始(替代原插件中的 readyup g_enb 判断)
bool IsGameLive()
{
	return L4D_HasAnySurvivorLeftSafeArea();
}

public void event_Round_Start(Event event, const char[] name, bool dontBroadcast)
{
	g_fRoundStartTime	= GetGameTime();
	isMapTransitioning	= false;	// 新回合开始, 上一回合的过关标记失效

	// 新回合开始: 清掉上一回合"被选中坦克"的冷却豁免
	ClearVotedTankExempt();

	// 回合开始后重置强制旁观计时器
	for (int i = 1; i <= MaxClients; i++)
	{
		ClearSpectatePenalty(i);
	}
}

// 战役过关: 幸存者已进入终点安全室 / 终局胜利, 服务器即将切换下一关
public void event_Map_Transition(Event event, const char[] name, bool dontBroadcast)
{
	MarkMapEnding();
}

public void event_Finale_Win(Event event, const char[] name, bool dontBroadcast)
{
	MarkMapEnding();
}

// 打上"已过关"标记, 并安排它在 MAP_END_FLAG_TIME 秒后自动失效
void MarkMapEnding()
{
	// 地图/回合刚开始时的过场动画(片头)会误报过关, 过滤掉
	if (GetGameTime() - g_fRoundStartTime < MAP_END_MIN_PLAY_TIME)
	{
		return;
	}

	isMapTransitioning = true;
	CreateTimer(MAP_END_FLAG_TIME, Timer_ClearMapEnding, _, TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_ClearMapEnding(Handle timer)
{
	isMapTransitioning = false;
	return Plugin_Continue;
}

// ====================================================
// 过关检测: 地图是否已过关、服务器即将切换到下一关
// ====================================================
// 对抗模式一张图分两个回合(半场): 第一回合打完只是换边重打同一张图, 不算
// "过关切下一关", 所以不阻止投票换图; 换边后的第二回合结束才是真的过关。
bool IsLevelAdvancingToNextMap()
{
	// 对抗第一回合(尚未换边)结束: 换边重打同一张图, 不视为过关
	if (L4D_IsVersusMode() && !GameRules_GetProp("m_bInSecondHalfOfRound"))
	{
		return false;
	}

	// 引擎自身状态: 服务器正在切换到下一关(最可靠的实时信号)
	if (GameRules_GetProp("m_bIsTransitioningToNextMap"))
	{
		return true;
	}

	// 过关事件已触发, 且尚未开始新回合/新地图
	return isMapTransitioning;
}

// 记录"放弃换图"的原因, 便于进服核对是哪个信号判定为已过关
void ReportMapChangeSkipped()
{
	LogMessage("更换地图 %s %s 未执行: 当前地图已过关, 即将切换下一关 (引擎切换状态=%d, 过关事件标记=%d, 对抗=%d, 第二回合=%d)",
			   g_ActiveVote.mapName, g_ActiveVote.mapDisplay,
			   GameRules_GetProp("m_bIsTransitioningToNextMap"),
			   isMapTransitioning ? 1 : 0,
			   L4D_IsVersusMode() ? 1 : 0,
			   GameRules_GetProp("m_bInSecondHalfOfRound"));
}

// 开局提示
public void OnClientPutInServer(int client)
{
	if (!IsFakeClient(client))
	{
		CreateTimer(5.0, g_hTimerAnnounce, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
	}
	ClearSpectatePenalty(client);
}

public Action g_hTimerAnnounce(Handle timer, any client)
{
	if ((client = GetClientOfUserId(client)) && IsClientInGame(client))
	{
		CPrintToChat(client, "[{olive}VOTE{default}]{green}请通过!votes投票进行游戏投票");
	}
	return Plugin_Continue;
}

public void OnMapStart()
{
	g_bMapEnding = false;
	ClearVoteExecution();
	ClearVotedTankExempt();	// 换图后清掉"被选中坦克"的冷却豁免, 避免状态残留
	isMapRestartPending = false;
	isMapTransitioning	 = false;
	g_fRoundStartTime	 = GetGameTime();
	MapCountdownTimer	= INVALID_HANDLE;

	if (IsBuiltinVoteInProgress())
	{
		CancelBuiltinVote();
	}

	ParseCampaigns();

	BeginVoteCooldown(15);

	for (int i = 1; i <= MaxClients; i++)
	{
		ClearSpectatePenalty(i);
		ClearPunishState(i);
	}
	PrecacheSound("buttons/blip1.wav");
}

public void OnClientDisconnect(int client)
{
    ClearSpectatePenalty(client);
    ClearPunishState(client);
    // 被选为"下一辆坦克"的玩家断线: 清掉冷却豁免, 避免状态残留
    if (g_iVotedTankClient == client) ClearVotedTankExempt();
}

public void OnMapEnd()
{
    g_bMapEnding = true;
    if (g_hVote != null && IsBuiltinVoteInProgress()) CancelBuiltinVote();
    ClearVoteExecution();
    delete g_hCooldownTimer;
    delete MapCountdownTimer;
    for (int i = 1; i <= MaxClients; i++)
    {
        ClearSpectatePenalty(i);
        ClearPunishState(i);
    }
}

public void OnPluginEnd()
{
    OnMapEnd();
}

void ClearVoteExecution()
{
    delete g_hActionTimer;
    delete g_hMapTimer;
    g_bVoteBusy = false;
    g_ActiveVote.type = None;
    g_iVoteGeneration++;
}

void BeginVoteCooldown(int seconds)
{
    delete g_hCooldownTimer;
    g_votedelay = (seconds > 0) ? seconds : 0;
    if (g_votedelay > 0 && !g_bMapEnding)
        g_hCooldownTimer = CreateTimer(1.0, Timer_VoteDelay, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

void ClearSpectatePenalty(int client)
{
    delete g_hPenaltyTimer[client];
    g_iSpectatePenaltyCounter[client] = 0;
    g_bSpectateAttempted[client] = false;
}

// ====================================================
// 主投票菜单 (adminmenu 风格 Menu, 不再使用 Panel)
// ====================================================
public Action Command_Votes(int client, int args)
{
	if (client == 0)
	{
		PrintToServer("[VOTE] sm_votes cannot be used by server.");
		return Plugin_Handled;
	}
	if (GetClientTeam(client) == L4D_TEAM_SPECTATE)
	{
		ReplyToCommand(client, "[VOTE] 旁观无法发起投票.");
		return Plugin_Handled;
	}
	if (!g_bEnable)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]投票菜单插件已关闭!");
		return Plugin_Handled;
	}
	if (IsTeamShuffleVoteBlocked())
	{
		CPrintToChat(client, "[{olive}VOTE{default}]队伍正在还原并被锁定，期间禁止发起投票，请等待还原完成");
		return Plugin_Handled;
	}

	ClearPunishState(client);	// 重新打开主菜单 = 放弃上一次没走完的处罚投票

	Menu menu = new Menu(Votes_Menu);
	menu.SetTitle("投票菜单");
	// 禁用的项目直接不加入菜单(不再显示"禁用中")
	if (VotensHpE_D) menu.AddItem("hp", "全体回血");
	if (VotensAlltalkE_D) menu.AddItem("alltalk", "调整全体语音");
	if (VotensRestartmapE_D) menu.AddItem("restartmap", "重置当前地图");
	if (VotensMapE_D) menu.AddItem("map", "投票更换官图");
	if (VotensMap2E_D) menu.AddItem("map2", "投票更换三方图");
	if (g_bVotensKickED || g_bVotensForceSpectateED) menu.AddItem("punish", "踢出或旁观玩家");
	if (g_bVotenForceDelLobby) menu.AddItem("dellobby", "强制删除游戏大厅");
	if (VotensForceStartGameE_D && !IsGameLive()) menu.AddItem("forcestart", "强制开始游戏");
	// 设置谁玩坦克: 只对感染者显示(非感染者看不到这一项)
	if (game_l4d2 && g_bVotensSetTankED && GetClientTeam(client) == L4D_TEAM_INFECTED) menu.AddItem("settank", "设置谁玩坦克");
	if (VotensHudE_D) menu.AddItem("hud", "开关顶部HUD");
	menu.ExitButton = true;

	// 所有项目都被禁用时的兜底: 提示并关掉菜单, 不显示空菜单
	if (menu.ItemCount == 0)
	{
		delete menu;
		CPrintToChat(client, "[{olive}VOTE{default}]所有投票项目都已被服务器禁用");
		return Plugin_Handled;
	}

	menu.Display(client, MENU_TIME);

	return Plugin_Handled;
}

public int Votes_Menu(Menu menu, MenuAction action, int client, int itemNum)
{
	if (action == MenuAction_Select)
	{
		char item[16];
		menu.GetItem(itemNum, item, sizeof(item));

		if (StrEqual(item, "hp"))
		{
			if (!VotensHpE_D)
			{
				CPrintToChat(client, "[{olive}VOTE{default}]全体回血已禁用");
				FakeClientCommand(client, "sm_votes");
			}
			else
			{
				FakeClientCommand(client, "voteshp");
			}
		}
		else if (StrEqual(item, "alltalk"))
		{
			if (!VotensAlltalkE_D)
			{
				CPrintToChat(client, "[{olive}VOTE{default}]调整全体语音已禁用");
				FakeClientCommand(client, "sm_votes");
			}
			else if (FindConVar("sv_alltalk").IntValue == 0)
			{
				FakeClientCommand(client, "votesalltalk");
			}
			else
			{
				FakeClientCommand(client, "votesalltalk2");
			}
		}
		else if (StrEqual(item, "restartmap"))
		{
			if (!VotensRestartmapE_D)
			{
				CPrintToChat(client, "[{olive}VOTE{default}]重置当前地图已禁用");
				FakeClientCommand(client, "sm_votes");
			}
			else
			{
				FakeClientCommand(client, "votesrestartmap");
			}
		}
		else if (StrEqual(item, "map"))
		{
			if (!VotensMapE_D)
			{
				CPrintToChat(client, "[{olive}VOTE{default}]投票更换官图已禁用,请使用游戏自带投票");
				FakeClientCommand(client, "sm_votes");
			}
			else
			{
				FakeClientCommand(client, "votesmapsmenu");
			}
		}
		else if (StrEqual(item, "map2"))
		{
			if (!VotensMap2E_D)
			{
				CPrintToChat(client, "[{olive}VOTE{default}]投票更换三方图已禁用");
				FakeClientCommand(client, "sm_votes");
			}
			else
			{
				FakeClientCommand(client, "votesmaps2menu");
			}
		}
		else if (StrEqual(item, "punish"))
		{
			if (!g_bVotensKickED && !g_bVotensForceSpectateED)
			{
				CPrintToChat(client, "[{olive}VOTE{default}]踢出玩家和强制玩家旁观都已禁用");
				FakeClientCommand(client, "sm_votes");
			}
			else
			{
				CreateVotePunishActionMenu(client);
			}
		}
		else if (StrEqual(item, "dellobby"))
		{
			if (!g_bVotenForceDelLobby)
			{
				CPrintToChat(client, "[{olive}VOTE{default}]强制删除游戏大厅已禁用");
				FakeClientCommand(client, "sm_votes");
			}
			else
			{
				FakeClientCommand(client, "votesforcedellobby");
			}
		}
		else if (StrEqual(item, "forcestart"))
		{
			if (!VotensForceStartGameE_D || IsGameLive())
			{
				CPrintToChat(client, "[{olive}VOTE{default}]强制开始已禁用");
				FakeClientCommand(client, "sm_votes");
			}
			else
			{
				FakeClientCommand(client, "votesforcestartgame");
			}
		}
		else if (StrEqual(item, "settank"))
		{
			// 双重保险: 菜单项本身只给感染者, 这里再拦一次
			if (!g_bVotensSetTankED || GetClientTeam(client) != L4D_TEAM_INFECTED)
			{
				CPrintToChat(client, "[{olive}VOTE{default}]设置谁玩坦克已禁用");
				FakeClientCommand(client, "sm_votes");
			}
			else
			{
				FakeClientCommand(client, "votessettank");
			}
		}
		else if (StrEqual(item, "hud"))
		{
			if (!VotensHudE_D)
			{
				CPrintToChat(client, "[{olive}VOTE{default}]开关顶部HUD已禁用");
				FakeClientCommand(client, "sm_votes");
			}
			else
			{
				FakeClientCommand(client, "voteshud");
			}
		}
	}
	else if (action == MenuAction_Cancel)
	{
		// 原插件在这里重新打开 readyup 面板, 已去除
	}
	else if (action == MenuAction_End)
	{
		delete menu;
	}
	return 0;
}

// ====================================================
// builtinvotes 投票 (官方投票界面)
// ====================================================
// 预格式化投票参数并转义 % : builtinvotes 会把 argument 再次当作格式串解析,
// 若文本中含 % 必须转义为 %%, 否则运行时报 "String formatted incorrectly"
void EscapeAndFormat(char[] buffer, int maxlength, const char[] format, const char[] text)
{
	char sEscaped[MAX_NAME_LENGTH];
	strcopy(sEscaped, sizeof(sEscaped), text);
	ReplaceString(sEscaped, sizeof(sEscaped), "%", "%%");
	Format(buffer, maxlength, format, sEscaped);
}

bool StartVote(int client, voteType type, const char[] argument, const char[] passText, VoteBroadcast broadcast, BuiltinVoteType builtinType = BuiltinVoteType_Custom_YesNo, int targetUserId = 0, const char[] targetName = "", const char[] targetSteamId = "", const char[] mapName = "", VoteScope scope = VoteScope_Public, int eligibleTeam = 0, float requiredQuorum = 0.0, float requiredApproval = 0.0)
{
    // 冷却豁免: 刚被"设置谁玩坦克"投票选中的玩家再次发起 settank 投票时, TestVoteDelay 跳过冷却判定
    bool bSkipVoteDelay = (type == settank && IsVotedTankCooldownExempt(client));
    if (!TestVoteDelay(client, bSkipVoteDelay) || !CanStartVotes(client)) return false;

	if (IsBuiltinVoteInProgress())
	{
		CPrintToChat(client, "[{olive}VOTE{default}]已经有了一个投票正在进行中");
		return false;
	}

	int  iTeam = GetClientTeam(client);
	int[] iPlayers = new int[MaxClients];
	int  iNumPlayers;

	// 被投票处罚的玩家(踢出 / 强制旁观)不参与投票:
	// builtinvotes 只会把投票界面发给这里列出的玩家, 不放进 iPlayers 就等于没有投票权
	// (即使用控制台手敲 Vote Yes/No 也不在投票池里).
	// 只对"针对某名玩家"的处罚投票生效; setTank 的目标是受益人, 仍保留投票权.
	int  iTarget	   = (targetUserId > 0) ? GetClientOfUserId(targetUserId) : 0;
	bool bTargetNoVote = (type == kick || type == forcespectate);

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || IsFakeClient(i)) continue;
		if (bTargetNoVote && i == iTarget) continue;

		// 处罚投票按资格范围筛选: 同队=目标所在队, 跨队=发起者所在队;
		// 对方队伍与旁观不进入投票池, 也不显示投票界面.
		if (scope != VoteScope_Public)
		{
			if (GetClientTeam(i) != eligibleTeam) continue;
			if (i == iTarget) continue;
			iPlayers[iNumPlayers++] = i;
			continue;
		}

		switch (broadcast)
		{
			case VoteBroadcast_All:
			{
				// 所有玩家
			}
			case VoteBroadcast_NotSpec:
			{
				if (GetClientTeam(i) == L4D_TEAM_SPECTATE) continue;
			}
			case VoteBroadcast_Team:
			{
				if (GetClientTeam(i) != iTeam) continue;
			}
		}
		iPlayers[iNumPlayers++] = i;
	}

	if (iNumPlayers == 0)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]没有可参与投票的玩家");
		return false;
	}

	// 小模式保护: 可投票人数不足时关闭处罚投票(1v1~4v4 默认关闭)
	if (scope != VoteScope_Public)
	{
		int iMinEligible = (scope == VoteScope_TeamOnly) ? g_iMinEligibleTeam : g_iMinEligibleCross;
		if (iMinEligible > 0 && iNumPlayers < iMinEligible)
		{
			CPrintToChat(client, "[{olive}VOTE{default}]当前模式可参与投票的真人玩家不足{green}%d{default}人，处罚投票已关闭（请联系管理员处理）", iMinEligible);
			return false;
		}
	}



	g_hVote = CreateBuiltinVote(VoteActionHandler, builtinType, BuiltinVoteAction_Cancel | BuiltinVoteAction_End);
	if (g_hVote == null)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]无法创建投票(请确认 builtinvotes 扩展已加载)");
		return false;
	}

    g_ActiveVote.type = type;
    g_ActiveVote.initiatorUserId = GetClientUserId(client);
    g_ActiveVote.targetUserId = targetUserId;
    g_ActiveVote.penaltySeconds = (iforcespectate_penalty > 0) ? iforcespectate_penalty : 0;
    g_ActiveVote.requiredPercent = g_fLimit;
    g_ActiveVote.scope = scope;
    g_ActiveVote.eligibleTeam = eligibleTeam;
    g_ActiveVote.eligibleCount = iNumPlayers;
    g_ActiveVote.requiredQuorum = requiredQuorum;
    g_ActiveVote.requiredApproval = (requiredApproval > 0.0) ? requiredApproval : g_fLimit;

	// 处罚投票: 把"谁投票、要多少票"直接写进聊天, 避免玩家看不懂结果
	if (scope != VoteScope_Public)
	{
		int iNeedCast = RoundToCeil(float(iNumPlayers) * requiredQuorum);
		if (iNeedCast < 1) iNeedCast = 1;
		int iNeedYes = RoundToCeil(float(iNeedCast) * g_ActiveVote.requiredApproval);
		if (iNeedYes < g_iPunishMinYes) iNeedYes = g_iPunishMinYes;
		if (scope == VoteScope_TeamOnly)
		{
			int iMajority = (iNumPlayers / 2) + 1;
			if (iNeedYes < iMajority) iNeedYes = iMajority;
		}
		CPrintToChatAll("[{olive}VOTE{default}]本投票仅由{green}%s队{default}裁决：至少{green}%d/%d{default}人参与、至少{green}%d{default}票同意(同意率需{green}%d%%{default})",
			(eligibleTeam == L4D_TEAM_INFECTED) ? "感染者" : "生还者",
			iNeedCast, iNumPlayers, iNeedYes, RoundToNearest(100.0 * g_ActiveVote.requiredApproval));
	}
    strcopy(g_ActiveVote.targetName, sizeof(g_ActiveVote.targetName), targetName);
    strcopy(g_ActiveVote.targetSteamId, sizeof(g_ActiveVote.targetSteamId), targetSteamId);
    strcopy(g_ActiveVote.mapName, sizeof(g_ActiveVote.mapName), mapName);
    strcopy(g_ActiveVote.mapDisplay, sizeof(g_ActiveVote.mapDisplay), passText);
    strcopy(g_ActiveVote.passText, sizeof(g_ActiveVote.passText), passText);
    g_bVoteBusy = true;
    g_iVoteGeneration++;
    SetBuiltinVoteArgument(g_hVote, argument);
	SetBuiltinVoteInitiator(g_hVote, client);
	if (broadcast == VoteBroadcast_Team)
	{
		SetBuiltinVoteTeam(g_hVote, iTeam);
	}
	SetBuiltinVoteResultCallback(g_hVote, VoteResultHandler);

	if (!DisplayBuiltinVote(g_hVote, iPlayers, iNumPlayers, VOTE_TIME))
	{
		delete g_hVote;
		g_hVote = null;
		ClearVoteExecution();
		CPrintToChat(client, "[{olive}VOTE{default}]无法发起投票");
		return false;
	}

	// 发起者默认投同意票(与官方投票行为一致)
	FakeClientCommand(client, "Vote Yes");

	return true;
}

public void VoteActionHandler(Handle vote, BuiltinVoteAction action, int param1, int param2)
{
	switch (action)
	{
		case BuiltinVoteAction_Cancel:
		{
			if (vote != g_hVote) return;
			CPrintToChatAll("[{olive}VOTE{default}]{lightgreen}投票已取消{default}");
			DisplayBuiltinVoteFail(vote, view_as<BuiltinVoteFailReason>(param1));
			BeginVoteCooldown(ivotedelay_time);
			ClearVoteExecution();
		}
		case BuiltinVoteAction_End:
		{
			if (g_hVote == vote) g_hVote = null;
			delete vote;
		}
	}
}

public void VoteResultHandler(Handle vote, int num_votes, int num_clients, const int[][] client_info, int num_items, const int[][] item_info)
{
	if (vote != g_hVote || !g_bVoteBusy || g_bMapEnding) return;

	// 逐客户端统计同意/反对: client_info 里 item == -1 表示未投票(弃权)
	int iYes = 0;
	int iNo  = 0;
	for (int i = 0; i < num_clients; i++)
	{
		int iItem = client_info[i][BUILTINVOTEINFO_CLIENT_ITEM];
		if (iItem == BUILTINVOTES_VOTE_YES) iYes++;
		else if (iItem == BUILTINVOTES_VOTE_NO) iNo++;
	}

	BeginVoteCooldown(ivotedelay_time);

	bool bPass = false;

	if (g_ActiveVote.scope == VoteScope_Public)
	{
		// 公共事务保持原规则: 未投票=反对, 分母为全部可投票人数
		float percent = (num_clients > 0) ? (float(iYes) / float(num_clients)) : 0.0;
		bPass = (num_clients > 0 && FloatCompare(percent, g_ActiveVote.requiredPercent) >= 0);

		if (bPass)
		{
			CPrintToChatAll("[{olive}VOTE{default}]{lightgreen}投票通过 {default}(同意：{green}%d%%{default}, 同意票：{green}%i/%i{default})",
				RoundToNearest(100.0 * percent), iYes, num_clients);
		}
		else
		{
			CPrintToChatAll("[{olive}VOTE{default}]{lightgreen}投票未通过 {default}至少需要{green}%d%%{default}的玩家同意。(同意： {green}%d%%{default}, 同意票： {green}%i/%i {default})",
				RoundToNearest(100.0 * g_ActiveVote.requiredPercent), RoundToNearest(100.0 * percent), iYes, num_clients);
		}
	}
	else
	{
		// 处罚投票: 分母=实际投票人数(未投票=弃权); 参与率 + 同意率 + 最少同意票 + 同队过半
		int iCast = iYes + iNo;
		int iEligible = g_ActiveVote.eligibleCount;
		float turnout  = (iEligible > 0) ? float(iCast) / float(iEligible) : 0.0;
		float approval = (iCast > 0) ? float(iYes) / float(iCast) : 0.0;

		bool bQuorumOk   = (turnout + 0.0001 >= g_ActiveVote.requiredQuorum);
		bool bApprovalOk = (approval + 0.0001 >= g_ActiveVote.requiredApproval);
		bool bMinYesOk   = (iYes >= g_iPunishMinYes);
		bool bMajorityOk = true;
		int  iMajority   = 0;
		if (g_ActiveVote.scope == VoteScope_TeamOnly)
		{
			iMajority   = (iEligible / 2) + 1;
			bMajorityOk = (iYes >= iMajority);
		}

		bPass = (bQuorumOk && bApprovalOk && bMinYesOk && bMajorityOk);

		if (bPass)
		{
			CPrintToChatAll("[{olive}VOTE{default}]{lightgreen}投票通过 {default}(参与 {green}%d/%d=%d%%{default}, 同意 {green}%d/%d=%d%%{default})",
				iCast, iEligible, RoundToNearest(100.0 * turnout), iYes, iCast, RoundToNearest(100.0 * approval));
		}
		else
		{
			char sReason[96];
			if (!bQuorumOk)
			{
				Format(sReason, sizeof(sReason), "参与不足 %d/%d (%d%% < %d%%)",
					iCast, iEligible, RoundToNearest(100.0 * turnout), RoundToNearest(100.0 * g_ActiveVote.requiredQuorum));
			}
			else if (!bMinYesOk || !bMajorityOk)
			{
				Format(sReason, sizeof(sReason), "同意票不足 %d 票%s",
					iYes, (g_ActiveVote.scope == VoteScope_TeamOnly) ? "（需本队过半）" : "");
			}
			else
			{
				Format(sReason, sizeof(sReason), "同意率不足 %d%% < %d%%",
					RoundToNearest(100.0 * approval), RoundToNearest(100.0 * g_ActiveVote.requiredApproval));
			}

			CPrintToChatAll("[{olive}VOTE{default}]{lightgreen}投票未通过 {default}%s{default} (参与 {green}%d/%d{default}, 同意 {green}%d/%d{default})",
				sReason, iCast, iEligible, iYes, iCast);
		}
	}

	if (bPass)
	{
		DisplayBuiltinVotePass(vote, g_ActiveVote.passText);
		g_hActionTimer = CreateTimer(3.0, COLD_DOWN, g_iVoteGeneration, TIMER_FLAG_NO_MAPCHANGE);
	}
	else
	{
		DisplayBuiltinVoteFail(vote, BuiltinVoteFail_Loses);
		ClearVoteExecution();
	}
}

// ====================================================
// 管理员: 强制通过当前投票
// ====================================================
// 只对"本插件发起且正在进行中"的投票生效. 走的是和玩家投到通过阈值完全相同的
// 执行链路: 先上投票冷却 -> 显示通过界面 -> 3 秒后由 COLD_DOWN 执行实际动作,
// 因此踢人/旁观/换图等所有投票类型都不需要单独处理.
public Action Command_ForceVotePass(int client, int args)
{
	if (!g_bVoteBusy || g_hVote == null || !IsBuiltinVoteInProgress())
	{
		ReplyToCommand(client, "[VOTE] 当前没有正在进行的投票");
		return Plugin_Handled;
	}

	if (g_bMapEnding)
	{
		ReplyToCommand(client, "[VOTE] 地图正在过关, 本次投票已失效");
		return Plugin_Handled;
	}

	if (client > 0)
	{
		CPrintToChatAll("[{olive}VOTE{default}]{olive} %N {default}以管理员身份强制通过了本次投票", client);
		LogMessage("%N 强制通过投票: 类型=%d, 目标=%s, 内容=%s",
			client, view_as<int>(g_ActiveVote.type), g_ActiveVote.targetName, g_ActiveVote.passText);
	}
	else
	{
		CPrintToChatAll("[{olive}VOTE{default}]服务器控制台强制通过了本次投票");
		LogMessage("服务器控制台强制通过投票: 类型=%d, 目标=%s, 内容=%s",
			view_as<int>(g_ActiveVote.type), g_ActiveVote.targetName, g_ActiveVote.passText);
	}

	BeginVoteCooldown(ivotedelay_time);
	DisplayBuiltinVotePass(g_hVote, g_ActiveVote.passText);

	// 与 VoteResultHandler 的通过分支保持一致: 3 秒后执行; 期间换图/取消由 generation 拦掉.
	delete g_hActionTimer;
	g_hActionTimer = CreateTimer(3.0, COLD_DOWN, g_iVoteGeneration, TIMER_FLAG_NO_MAPCHANGE);

	return Plugin_Handled;
}

// ====================================================
// 各投票命令
// ====================================================
public Action Command_VoteHp(int client, int args)
{
	if (g_bEnable && VotensHpE_D)
	{
		if (!TestVoteDelay(client)) return Plugin_Handled;
		if (!CanStartVotes(client)) return Plugin_Handled;

		char SteamId[35];
		GetClientAuthId(client, AuthId_Steam2, SteamId, sizeof(SteamId));
		LogMessage("%N(%s) 发起了一个投票: 全体回血!", client, SteamId);	//記錄在log文件

		CPrintToChatAll("[{olive}VOTE{default}]{olive} %N {default}发起了一个投票: {blue}全体回血{default}, 只有游戏中的玩家才能参与投票", client);
		StartVote(client, hp, "是否全体回血?", "全体回血", VoteBroadcast_NotSpec);
	}
	else if (!g_bEnable || !VotensHpE_D)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]投票被禁止");
	}
	return Plugin_Handled;
}

public Action Command_Votesforcestartgame(int client, int args)
{
	if (g_bEnable && VotensForceStartGameE_D)
	{
		if (IsGameLive())
		{
			PrintToChatAll("[{olive}VOTE{default}]游戏已开始!");
			return Plugin_Handled;
		}
		if (!TestVoteDelay(client)) return Plugin_Handled;
		if (!CanStartVotes(client)) return Plugin_Handled;


		char SteamId[35];
		GetClientAuthId(client, AuthId_Steam2, SteamId, sizeof(SteamId));
		LogMessage("%N(%s) 发起了一个投票: 强制开始游戏!", client, SteamId);	//記錄在log文件

		CPrintToChatAll("[{olive}VOTE{default}]{olive} %N {default}发起了一个投票: {blue}强制开始游戏{default}, 只有游戏中的玩家才能参与投票", client);
		StartVote(client, forcestartgame, "是否强制开始游戏?", "强制开始游戏", VoteBroadcast_NotSpec);
	}
	else if (!g_bEnable || !VotensForceStartGameE_D)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]投票被禁止");
	}
	return Plugin_Handled;
}

// ====================================================
// 设置谁玩坦克 (仅感染者可发起, 候选为感染者阵营玩家, 包含发起者自己)
// ====================================================
public Action Command_VotesSetTank(int client, int args)
{
	if (client == 0 || client > MaxClients)
	{
		return Plugin_Handled;
	}

	if (!game_l4d2)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]设置谁玩坦克只在 L4D2 里可用");
		return Plugin_Handled;
	}

	if (!g_bEnable || !g_bVotensSetTankED)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]设置谁玩坦克已被服务器禁用");
		return Plugin_Handled;
	}

	// 命令入口也要拦: 非感染者直接手打命令同样拒绝
	if (GetClientTeam(client) != L4D_TEAM_INFECTED)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]只有感染者才能发起设置谁玩坦克的投票");
		return Plugin_Handled;
	}

	// 冷却豁免: 刚被本投票选为下一辆坦克的玩家再次发起时不需要等投票冷却(仍需过 CanStartVotes)
	if (!TestVoteDelay(client, IsVotedTankCooldownExempt(client))) return Plugin_Handled;
	if (!CanStartVotes(client)) return Plugin_Handled;

	CreateVoteSetTankTargetMenu(client);
	return Plugin_Handled;
}

// 候选: 感染者阵营玩家（包含发起者自己，服主要求投票者也能投给自己）
void CreateVoteSetTankTargetMenu(int client)
{
	Menu menu = new Menu(Menu_VoteSetTankTarget);
	menu.SetTitle("请选择要让谁玩坦克");

	// 随机选项放在第一位: 不指定玩家, 投票通过后再从当前感染者里随机挑 1 人
	menu.AddItem("random", "随机选一名感染者");

	char sUserId[32];
	char sName[MAX_NAME_LENGTH];
	int  iPlayers = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || IsFakeClient(i)) continue;
		if (GetClientTeam(i) != L4D_TEAM_INFECTED) continue;

		Format(sUserId, sizeof(sUserId), "%d", GetClientUserId(i));
		if (GetClientName(i, sName, sizeof(sName)))
		{
			menu.AddItem(sUserId, sName);
			iPlayers++;
		}
	}

	// 没有可选目标时给提示, 不显示只剩"随机"的空菜单
	if (iPlayers == 0)
	{
		delete menu;
		CPrintToChat(client, "[{olive}VOTE{default}]没有可选择的感染者玩家");
		return;
	}

	menu.ExitBackButton = true;
	menu.ExitButton	   = true;
	menu.Display(client, MENU_TIME);
}

public int Menu_VoteSetTankTarget(Menu menu, MenuAction action, int client, int param2)
{
	if (action == MenuAction_Select)
	{
		if (!IsClientInGame(client)) return 0;

		char sInfo[32];
		if (!menu.GetItem(param2, sInfo, sizeof(sInfo))) return 0;

		// 随机选项: 不指定玩家, 直接发起"随机"投票(通过后由 ApplySetTankVote 随机选人)
		if (StrEqual(sInfo, "random"))
		{
			StartSetTankRandomVote(client);
			return 0;
		}

		int player = GetClientOfUserId(StringToInt(sInfo));
		if (player <= 0 || !IsClientInGame(player) || IsFakeClient(player))
		{
			CPrintToChat(client, "[{olive}VOTE{default}]该玩家已不在游戏中, 请重新选择!");
			CreateVoteSetTankTargetMenu(client);
			return 0;
		}

		// 发起者自己也是合法目标（可投票让自己玩坦克）
		if (GetClientTeam(player) != L4D_TEAM_INFECTED)
		{
			CPrintToChat(client, "[{olive}VOTE{default}]该玩家已不是感染者, 请重新选择!");
			CreateVoteSetTankTargetMenu(client);
			return 0;
		}

		StartSetTankVote(client, player);
	}
	else if (action == MenuAction_Cancel)
	{
		if (param2 == MenuCancel_ExitBack)
			FakeClientCommand(client, "sm_votes");
	}
	else if (action == MenuAction_End)
	{
		delete menu;
	}
	return 0;
}

// 发起投票: 只有感染者阵营参与
void StartSetTankVote(int client, int target)
{
	if (!IsClientInGame(client) || !IsClientInGame(target)) return;
	if (GetClientTeam(client) != L4D_TEAM_INFECTED || GetClientTeam(target) != L4D_TEAM_INFECTED) return;

	// 菜单打开期间 cvar 可能被关掉
	if (!g_bVotensSetTankED)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]设置谁玩坦克已被服务器禁用");
		return;
	}

	// 冷却豁免: 同上, 刚被本投票选中的人再次发起时跳过投票冷却
	if (!TestVoteDelay(client, IsVotedTankCooldownExempt(client))) return;
	if (!CanStartVotes(client)) return;

	char sTargetName[MAX_NAME_LENGTH];
	GetClientName(target, sTargetName, sizeof(sTargetName));

	char sSteamId[35];
	GetClientAuthId(client, AuthId_Steam2, sSteamId, sizeof(sSteamId));

	char sNameEsc[MAX_NAME_LENGTH];
	EscapePercent(sTargetName, sNameEsc, sizeof(sNameEsc));

	char sArgument[192];
	Format(sArgument, sizeof(sArgument), "是否让 %s 玩坦克?", sNameEsc);

	char sPassText[128];
	Format(sPassText, sizeof(sPassText), "设置下一辆坦克: %s", sNameEsc);

	LogMessage("%N(%s) 发起投票: 设置 %s 玩坦克", client, sSteamId, sTargetName);
	CPrintToChatAll("[{olive}VOTE{default}]{olive} %N {default}发起投票: {blue}设置 %s 玩坦克{default}, 只有感染者可以参与投票", client, sTargetName);

	StartVote(client, settank, sArgument, sPassText, VoteBroadcast_Team, BuiltinVoteType_Custom_YesNo, GetClientUserId(target), sTargetName);
}

// 发起投票: 随机选一名感染者玩坦克 (投票类型/参与范围/门槛与指定玩家模式完全一致)
void StartSetTankRandomVote(int client)
{
	if (!IsClientInGame(client) || GetClientTeam(client) != L4D_TEAM_INFECTED) return;

	// 菜单打开期间 cvar 可能被关掉
	if (!g_bVotensSetTankED)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]设置谁玩坦克已被服务器禁用");
		return;
	}

	// 冷却豁免与指定玩家模式一致: 刚被选中的人再发起时不用等投票冷却
	if (!TestVoteDelay(client, IsVotedTankCooldownExempt(client))) return;
	if (!CanStartVotes(client)) return;

	char sSteamId[35];
	GetClientAuthId(client, AuthId_Steam2, sSteamId, sizeof(sSteamId));

	LogMessage("%N(%s) 发起投票: 随机设置一名感染者玩坦克", client, sSteamId);
	CPrintToChatAll("[{olive}VOTE{default}]{olive} %N {default}发起投票: {blue}随机选一名感染者玩坦克{default}, 只有感染者可以参与投票", client);

	// targetUserId 传 0 = 随机模式标记: 投票通过后由 ApplySetTankVote 再从当前感染者里随机挑人
	StartVote(client, settank, "是否随机选一名感染者玩坦克?", "设置下一辆坦克: 随机", VoteBroadcast_Team, BuiltinVoteType_Custom_YesNo, 0, "随机");
}

// 投票通过后: 通过 sm_givetank 设置"接下来由谁玩坦克"
// (不再直接 L4D_ReplaceTank 抢走当前坦克 —— 直接换人会打乱坦克控制插件的排队/传递次数记录)
void ApplySetTankVote()
{
	// sm_givetank 由坦克控制插件(l4d_tank_control_eq)提供.
	// 注意: 本插件在 cfg/sharedplugins.cfg 里先于坦克控制插件加载(它在各模式的 startup 链里),
	// 所以不能在本插件加载时判断 native 可用性, 必须在投票执行时按"命令是否存在"判断.
	if (!CommandExists("sm_givetank"))
	{
		CPrintToChatAll("[{olive}VOTE{default}]坦克控制插件未加载或启动顺序不对(找不到 sm_givetank), 设置坦克已取消");
		LogMessage("设置坦克投票失败: sm_givetank 不存在(坦克控制插件未加载/加载失败)");
		return;
	}

	// 随机模式在发起时把 targetUserId 记为 0(指定玩家模式的 userid 必 > 0), 通过后才真正选人
	bool bRandom = (g_ActiveVote.targetUserId == 0);
	int  target;
	if (bRandom)
	{
		target = PickRandomInfectedForTank();
		if (target <= 0)
		{
			CPrintToChatAll("[{olive}VOTE{default}]当前没有符合条件的感染者, 随机设置坦克已取消");
			LogMessage("设置坦克投票失败(随机): 当前没有符合条件的感染者");
			return;
		}
	}
	else
	{
		// 投票期间目标可能已离线/换队
		target = GetClientOfUserId(g_ActiveVote.targetUserId);
		if (target <= 0 || !IsClientInGame(target) || IsFakeClient(target) || GetClientTeam(target) != L4D_TEAM_INFECTED)
		{
			CPrintToChatAll("[{olive}VOTE{default}]目标玩家已离线或不再是感染者, 设置坦克已取消");
			LogMessage("设置坦克投票失败: 目标玩家 %s 无效", g_ActiveVote.targetName);
			return;
		}
	}

	// 交给坦克控制插件排队: 服务器控制台执行 sm_givetank, 由它设置"将要玩的坦克"并广播.
	// 传 #userid 而不是昵称: 昵称含空格/特殊字符时 FindTarget 也不会认错人.
	ServerCommand("sm_givetank #%d", GetClientUserId(target));

	// 记下这位玩家(随机模式记的是实际随机到的人): 他自己再发起 votessettank 时不用等投票冷却,
	// 断线/换图/新回合时清理(见 OnClientDisconnect / OnMapStart / event_Round_Start).
	g_iVotedTankUserId = GetClientUserId(target);
	g_iVotedTankClient = target;

	if (bRandom)
	{
		CPrintToChatAll("[{olive}VOTE{default}]随机选中 {olive}%N{default} 成为下一辆坦克的操控者(由坦克控制插件安排)", target);
		LogMessage("设置坦克投票通过(随机): 下一辆坦克 -> %N", target);
	}
	else
	{
		CPrintToChatAll("[{olive}VOTE{default}]已将 {olive}%N{default} 设置为下一辆坦克的操控者(由坦克控制插件安排)", target);
		LogMessage("设置坦克投票通过: 下一辆坦克 -> %N", target);
	}
}

// 随机模式: 从当前所有符合条件的感染者(真人 / 在游戏中 / team 3)里随机挑 1 人.
// 返回 0 表示当前没有可选目标, 调用方按"目标无效"提示并取消, 不报错.
int PickRandomInfectedForTank()
{
	int[] iCandidates = new int[MaxClients];
	int  iCount;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || IsFakeClient(i)) continue;
		if (GetClientTeam(i) != L4D_TEAM_INFECTED) continue;
		iCandidates[iCount++] = i;
	}
	if (iCount == 0) return 0;
	return iCandidates[GetRandomInt(0, iCount - 1)];
}

// 冷却豁免: 刚被"设置谁玩坦克"投票选中的玩家, 自己再次发起同种投票时不需要等投票冷却.
// 只作用在这条链路(TestVoteDelay 的 bIgnoreCooldown 参数), 其它投票命令的冷却逻辑不变.
bool IsVotedTankCooldownExempt(int client)
{
	if (g_iVotedTankUserId == 0 || client < 1 || client > MaxClients) return false;
	if (!IsClientInGame(client)) return false;
	return GetClientUserId(client) == g_iVotedTankUserId;
}

void ClearVotedTankExempt()
{
	g_iVotedTankUserId = 0;
	g_iVotedTankClient = 0;
}

public Action Command_VoteHud(int client, int args)
{
	if (g_bEnable && VotensHudE_D)
	{
		if (!TestVoteDelay(client)) return Plugin_Handled;
		if (!CanStartVotes(client)) return Plugin_Handled;

		char SteamId[35];
		GetClientAuthId(client, AuthId_Steam2, SteamId, sizeof(SteamId));
		LogMessage("%N(%s) 发起了一个投票: 开关顶部HUD!", client, SteamId);	//記錄在log文件

		CPrintToChatAll("[{olive}VOTE{default}]{olive} %N {default}发起了一个投票: {blue}开关顶部HUD{default}, 所有玩家都可以参与投票", client);
		StartVote(client, hud, "是否开关顶部HUD?", "开关顶部HUD", VoteBroadcast_All);
	}
	else if (!g_bEnable || !VotensHudE_D)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]投票被禁止");
	}
	return Plugin_Handled;
}

public Action Command_Votesforcedellobby(int client, int args)
{
	if (g_bEnable && g_bVotenForceDelLobby)
	{
		if (!TestVoteDelay(client)) return Plugin_Handled;
		if (!CanStartVotes(client)) return Plugin_Handled;

		char SteamId[35];
		GetClientAuthId(client, AuthId_Steam2, SteamId, sizeof(SteamId));
		LogMessage("%N(%s) 发起了一个投票: 删除匹配大厅!", client, SteamId);	//紀錄在log文件

		CPrintToChatAll("[{olive}VOTE{default}]{olive}%N{default}发起了一个投票: {blue}删除匹配大厅 {default}删除大厅用来解决卡大厅问题或者关闭匹配.请慎重投票!", client);
		StartVote(client, forcedellobby, "是否删除匹配大厅?", "删除匹配大厅", VoteBroadcast_All);
	}
	else if (!g_bEnable || !g_bVotenForceDelLobby)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]投票被禁止");
	}
	return Plugin_Handled;
}

public Action Command_VoteAlltalk(int client, int args)
{
	if (g_bEnable && VotensAlltalkE_D)
	{
		if (!TestVoteDelay(client)) return Plugin_Handled;
		if (!CanStartVotes(client)) return Plugin_Handled;

		char SteamId[35];
		GetClientAuthId(client, AuthId_Steam2, SteamId, sizeof(SteamId));
		LogMessage("%N(%s) 发起了一个投票: 开启全体语音!", client, SteamId);	//紀錄在log文件

		CPrintToChatAll("[{olive}VOTE{default}]{olive}%N{default}发起了一个投票: {blue}开启全体语音", client);
		StartVote(client, alltalk, "是否开启全体语音?", "开启全体语音", VoteBroadcast_All);
	}
	else if (!g_bEnable || !VotensAlltalkE_D)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]投票被禁止");
	}
	return Plugin_Handled;
}

public Action Command_VoteAlltalk2(int client, int args)
{
	if (g_bEnable && VotensAlltalkE_D)
	{
		if (!TestVoteDelay(client)) return Plugin_Handled;
		if (!CanStartVotes(client)) return Plugin_Handled;

		char SteamId[35];
		GetClientAuthId(client, AuthId_Steam2, SteamId, sizeof(SteamId));
		LogMessage("%N(%s) 发起了一个投票: 关闭全体语音!", client, SteamId);	//紀錄在log文件

		CPrintToChatAll("[{olive}VOTE{default}]{olive} %N {default}发起投票: {blue}关闭全体语音", client);
		StartVote(client, alltalk2, "是否关闭全体语音?", "关闭全体语音", VoteBroadcast_All);
	}
	else if (!g_bEnable || !VotensAlltalkE_D)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]投票被禁止");
	}
	return Plugin_Handled;
}

public Action Command_VoteRestartmap(int client, int args)
{
	if (g_bEnable && VotensRestartmapE_D)
	{
		if (!TestVoteDelay(client)) return Plugin_Handled;
		if (!CanStartVotes(client)) return Plugin_Handled;

		char SteamId[35];
		GetClientAuthId(client, AuthId_Steam2, SteamId, sizeof(SteamId));
		LogMessage("%N(%s) 发起了一个投票: 重置当前地图!", client, SteamId);	//紀錄在log文件

		CPrintToChatAll("[{olive}VOTE{default}]{olive} %N {default}发起了一个投票: {blue}重置当前地图 {default}, 只有游戏中的玩家才能参与投票", client);
		StartVote(client, restartmap, "是否重置当前地图?", "重置当前地图", VoteBroadcast_NotSpec);
	}
	else if (!g_bEnable || !VotensRestartmapE_D)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]投票被禁止");
	}
	return Plugin_Handled;
}

// ====================================================
// 踢出玩家 / 强制玩家旁观 (合并入口 + 4 级菜单)
// 1级主菜单"踢出或旁观玩家" -> 2级(踢出 / 强制旁观)
// -> 3级(全体玩家) -> 4级(投票理由) -> 游戏原生投票(全体玩家投票)
// ====================================================

// 踢出玩家: 保留旧的直接指令入口, 跳过 2 级菜单直接选人
public Action Command_VotesKick(int client, int args)
{
	if (client == 0) return Plugin_Handled;
	if (g_bEnable && g_bVotensKickED)
	{
		if (TestVoteDelay(client) && CanStartVotes(client)) BeginPunishFlow(client, PUNISH_KICK);
	}
	else if (!g_bEnable || !g_bVotensKickED)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]已禁止踢出玩家");
	}
	return Plugin_Handled;
}

// 强制玩家旁观: 保留旧的直接指令入口
public Action Command_Votesforcespectate(int client, int args)
{
	if (client == 0) return Plugin_Handled;
	if (g_bEnable && g_bVotensForceSpectateED)
	{
		if (TestVoteDelay(client) && CanStartVotes(client)) BeginPunishFlow(client, PUNISH_SPECTATE);
	}
	else if (!g_bEnable || !g_bVotensForceSpectateED)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]强制玩家旁观已被禁止");
	}
	return Plugin_Handled;
}

void BeginPunishFlow(int client, int iAction)
{
	ClearPunishState(client);	// 放弃上一次没走完的处罚流程(含"其他"的聊天输入等待), 防止旧状态串到这次
	g_iPunishAction[client] = iAction;
	CreateVotePunishTargetMenu(client);
}

// 2级菜单: 选择处罚方式(原来 1 级菜单里的两个选项)
void CreateVotePunishActionMenu(int client)
{
	Menu menu = new Menu(Menu_VotePunishAction);
	menu.SetTitle("踢出或旁观玩家");
	menu.AddItem("kick", g_bVotensKickED ? "踢出玩家" : "踢出玩家 (禁用中)");
	menu.AddItem("spectate", g_bVotensForceSpectateED ? "强制玩家旁观" : "强制玩家旁观 (禁用中)");
	// 两个都禁用时不显示空菜单
	if (!g_bVotensKickED && !g_bVotensForceSpectateED)
	{
		delete menu;
		CPrintToChat(client, "[{olive}VOTE{default}]踢出玩家和强制玩家旁观都已禁用");
		return;
	}
	menu.ExitBackButton = true;
	menu.ExitButton	   = true;
	menu.Display(client, MENU_TIME);
}

public int Menu_VotePunishAction(Menu menu, MenuAction action, int client, int param2)
{
	if (action == MenuAction_Select)
	{
		char sItem[16];
		menu.GetItem(param2, sItem, sizeof(sItem));

		int iAction = PUNISH_NONE;
		if (StrEqual(sItem, "kick"))
		{
			if (!g_bVotensKickED)
			{
				CPrintToChat(client, "[{olive}VOTE{default}]踢出玩家已禁用");
				CreateVotePunishActionMenu(client);
				return 0;
			}
			iAction = PUNISH_KICK;
		}
		else if (StrEqual(sItem, "spectate"))
		{
			if (!g_bVotensForceSpectateED)
			{
				CPrintToChat(client, "[{olive}VOTE{default}]强制玩家旁观已禁用");
				CreateVotePunishActionMenu(client);
				return 0;
			}
			iAction = PUNISH_SPECTATE;
		}

		if (iAction == PUNISH_NONE || !IsClientInGame(client)) return 0;

		// 先卡一道冷却/人数/投票进行中, 免得走到第4级才被拒绝
		if (!TestVoteDelay(client) || !CanStartVotes(client)) return 0;

		BeginPunishFlow(client, iAction);
	}
	else if (action == MenuAction_Cancel)
	{
		if (param2 == MenuCancel_ExitBack)
			FakeClientCommand(client, "sm_votes");
		else
			ClearPunishState(client);
	}
	else if (action == MenuAction_End)
	{
		delete menu;
	}
	return 0;
}

// 3级菜单: 选择要处罚的玩家 (全体玩家, 不再限制阵营)
void CreateVotePunishTargetMenu(int client)
{
	Menu menu = new Menu(Menu_VotePunishTarget);
	menu.SetTitle((g_iPunishAction[client] == PUNISH_SPECTATE) ? "请选择你要强制旁观的玩家" : "请选择你要踢出的玩家");

	char sUserId[32];
	char sName[MAX_NAME_LENGTH];
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || IsFakeClient(i)) continue;

		Format(sUserId, sizeof(sUserId), "%d", GetClientUserId(i));
		if (GetClientName(i, sName, sizeof(sName)))
			menu.AddItem(sUserId, sName);
	}

	menu.ExitBackButton = true;
	menu.ExitButton	   = true;
	menu.Display(client, MENU_TIME);
}

public int Menu_VotePunishTarget(Menu menu, MenuAction action, int client, int param2)
{
	if (action == MenuAction_Select)
	{
		if (!IsClientInGame(client)) return 0;

		char sInfo[32];
		menu.GetItem(param2, sInfo, sizeof(sInfo));

		int iAction = g_iPunishAction[client];
		int player	= GetClientOfUserId(StringToInt(sInfo));

		if (iAction == PUNISH_NONE || player <= 0 || !IsClientInGame(player))
		{
			CPrintToChat(client, "[{olive}VOTE{default}]该玩家已不在游戏中, 请重新选择!");
			CreateVotePunishTargetMenu(client);
			return 0;
		}

		if (player == client)
		{
			CPrintToChat(client, "[{olive}VOTE{default}]不能投票处罚你自己, 请重新选择");
			CreateVotePunishTargetMenu(client);
			return 0;
		}

		if (HasAccess(player, g_sKickImmueAccesslvl))
		{
			if (iAction == PUNISH_KICK)
				CPrintToChat(client, "[{olive}VOTE{default}]该玩家无法被踢出，请重新选择你想踢出的玩家!");
			else
				CPrintToChat(client, "[{olive}VOTE{default}]该玩家无法被强制旁观，请重新选择!");
			CPrintToChat(player, "[{olive}VOTE{default}]{olive}%N{default}尝试投票处罚你, 但你拥有权限无法被处罚", client);
			CreateVotePunishTargetMenu(client);
			return 0;
		}

		g_iPunishTargetUserId[client] = GetClientUserId(player);
		CreateVoteReasonMenu(client);
	}
	else if (action == MenuAction_Cancel)
	{
		if (param2 == MenuCancel_ExitBack)
		{
			g_iPunishTargetUserId[client] = 0;
			CreateVotePunishActionMenu(client);
		}
		else
			ClearPunishState(client);
	}
	else if (action == MenuAction_End)
	{
		delete menu;
	}
	return 0;
}

// 4级菜单: 选择投票理由
void CreateVoteReasonMenu(int client)
{
	Menu menu = new Menu(Menu_VoteReason);
	menu.SetTitle("请选择投票理由");

	char sInfo[8];
	char sItem[48];
	for (int i = 0; i < sizeof(g_sVoteReasons); i++)
	{
		IntToString(i, sInfo, sizeof(sInfo));
		if (i == REASON_OTHER_INDEX)
			Format(sItem, sizeof(sItem), "%d.%s(聊天输入)", i + 1, g_sVoteReasons[i]);
		else
			Format(sItem, sizeof(sItem), "%d.%s", i + 1, g_sVoteReasons[i]);
		menu.AddItem(sInfo, sItem);
	}

	menu.ExitBackButton = true;
	menu.ExitButton	   = true;
	menu.Display(client, MENU_TIME);
}

public int Menu_VoteReason(Menu menu, MenuAction action, int client, int param2)
{
	if (action == MenuAction_Select)
	{
		if (!IsClientInGame(client)) return 0;

		char sInfo[8];
		if (!menu.GetItem(param2, sInfo, sizeof(sInfo))) return 0;
		if (sInfo[0] < '0' || sInfo[0] > '9') return 0;	   // 理由下标一定是我们自己塞的数字
		int iReason = StringToInt(sInfo);

		if (iReason == REASON_OTHER_INDEX)
		{
			BeginReasonChatInput(client);
			return 0;
		}

		if (iReason < 0 || iReason >= sizeof(g_sVoteReasons)) return 0;
		StartPunishVote(client, g_sVoteReasons[iReason]);
	}
	else if (action == MenuAction_Cancel)
	{
		if (param2 == MenuCancel_ExitBack)
			CreateVotePunishTargetMenu(client);
		else
			ClearPunishState(client);
	}
	else if (action == MenuAction_End)
	{
		delete menu;
	}
	return 0;
}

// 选"其他": 让玩家在聊天框输入理由(最多取前 REASON_INPUT_MAX 个字符)
void BeginReasonChatInput(int client)
{
	// 不用 TIMER_FLAG_NO_MAPCHANGE: 换图时 SourceMod 会直接释放该句柄, 我们数组里留的就是
	// 野句柄, 之后 delete 会报 Invalid Handle. 统一由 ClearPunishState 手动关闭.
	delete g_hReasonInputTimer[client];
	g_hReasonInputTimer[client] = CreateTimer(REASON_INPUT_TIME, Timer_ReasonInputTimeout, client);

	CPrintToChat(client, "[{olive}VOTE{default}]请在聊天框输入理由(最多{green}%d{default}个字), {red}%d{default}秒内有效", REASON_INPUT_MAX, RoundToNearest(REASON_INPUT_TIME));
	PrintHintText(client, "在聊天框输入投票理由(最多 %d 个字)", REASON_INPUT_MAX);
}

public Action Timer_ReasonInputTimeout(Handle timer, int client)
{
	if (client <= 0 || client > MaxClients) return Plugin_Stop;
	if (g_hReasonInputTimer[client] != timer) return Plugin_Stop;	// 已被清理或换了新的计时器

	g_hReasonInputTimer[client] = null;	   // 先摘掉自己, 免得 ClearPunishState 去删正在运行的本计时器
	ClearPunishState(client);

	if (IsClientInGame(client))
		CPrintToChat(client, "[{olive}VOTE{default}]输入理由超时, 投票已取消");

	return Plugin_Stop;
}

// 监听聊天输出: 正在等"其他"理由时, 把这条聊天当理由用掉(不再广播出去)
public Action OnClientSayCommand(int client, const char[] command, const char[] sArgs)
{
	if (client <= 0 || client > MaxClients) return Plugin_Continue;
	if (g_hReasonInputTimer[client] == null) return Plugin_Continue;

	char sInput[128];
	strcopy(sInput, sizeof(sInput), sArgs);
	TrimString(sInput);

	// 空消息 / 聊天指令(!xxx、/xxx)不当作理由, 继续等待
	if (sInput[0] == '\0' || sInput[0] == '!' || sInput[0] == '/') return Plugin_Continue;

	delete g_hReasonInputTimer[client];
	g_hReasonInputTimer[client] = null;

	char sReason[64];
	Utf8Truncate(sInput, sReason, sizeof(sReason), REASON_INPUT_MAX);
	if (sReason[0] == '\0')
	{
		ClearPunishState(client);
		return Plugin_Handled;
	}

	// 输入里的 {} 会被 multicolors 当成颜色标签, 去掉防止注入颜色
	ReplaceString(sReason, sizeof(sReason), "{", "");
	ReplaceString(sReason, sizeof(sReason), "}", "");

	if (StartPunishVote(client, sReason))
		CPrintToChat(client, "[{olive}VOTE{default}]已使用你输入的理由: {blue}%s", sReason);

	return Plugin_Handled;
}

// 按 UTF-8 首字节判断该字符占几个字节(只看低 8 位, 不受 char 符号扩展影响)
int Utf8CharBytes(int iByte)
{
	if ((iByte & 0xF8) == 0xF0) return 4;
	if ((iByte & 0xF0) == 0xE0) return 3;
	if ((iByte & 0xE0) == 0xC0) return 2;
	return 1;
}

// 按 UTF-8 字符数截断(不是按字节), 避免把中文/emoji 截成半个字符
void Utf8Truncate(const char[] sInput, char[] sOutput, int iOutputLen, int iMaxChars)
{
	int iLen   = strlen(sInput);
	int iBytes = 0;
	int iChars = 0;

	while (iBytes < iLen && iChars < iMaxChars)
	{
		int iSize = Utf8CharBytes(sInput[iBytes]);
		if (iSize < 1 || iBytes + iSize > iLen) break;	  // 末尾被截断的半个字符直接丢掉
		iBytes += iSize;
		iChars++;
	}

	if (iBytes > iOutputLen - 1)
	{
		// 输出缓冲比字符上限更小时, 退回上一个字符边界, 保证不会写出半个 UTF-8 字符
		iBytes = iOutputLen - 1;
		int iByte;
		while (iBytes > 0)
		{
			iByte = sInput[iBytes];
			if ((iByte & 0xC0) != 0x80) break;	// 不在续字节上 = 已落在字符边界
			iBytes--;
		}
	}

	for (int i = 0; i < iBytes; i++) sOutput[i] = sInput[i];
	sOutput[iBytes] = '\0';
}

// 转义 builtinvotes 参数里的 %: 它会把 argument 再当格式串解析一次
void EscapePercent(const char[] sText, char[] sBuffer, int iMaxLength)
{
	strcopy(sBuffer, iMaxLength, sText);
	ReplaceString(sBuffer, iMaxLength, "%", "%%");
}

// 最后一步: 玩家 + 理由 -> 游戏原生投票界面(全体玩家投票). 返回投票是否真的发起成功
bool StartPunishVote(int client, const char[] sReason)
{
	if (client <= 0 || client > MaxClients || !IsClientInGame(client)) return false;

	int iAction	   = g_iPunishAction[client];
	int iTargetUid = g_iPunishTargetUserId[client];
	ClearPunishState(client);	// 一次投票只消费一次, 防止重复发起

	if (iAction == PUNISH_NONE || iTargetUid <= 0)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]处罚投票信息已失效, 请重新选择");
		return false;
	}

	if (iAction == PUNISH_KICK && !g_bVotensKickED)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]踢出玩家已禁用");
		return false;
	}
	if (iAction == PUNISH_SPECTATE && !g_bVotensForceSpectateED)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]强制玩家旁观已禁用");
		return false;
	}

	int player = GetClientOfUserId(iTargetUid);
	if (player <= 0 || !IsClientInGame(player) || IsFakeClient(player))
	{
		CPrintToChat(client, "[{olive}VOTE{default}]该玩家已不在游戏中, 请重新选择!");
		return false;
	}

	if (HasAccess(player, g_sKickImmueAccesslvl))
	{
		CPrintToChat(client, "[{olive}VOTE{default}]该玩家拥有权限, 无法被投票处罚");
		return false;
	}

	if (!TestVoteDelay(client)) return false;
	if (!CanStartVotes(client)) return false;

	// 处罚投票分圈: 同队=目标所在队, 跨队=发起者所在队; 与选择的理由无关.
	bool bCross = (GetClientTeam(client) != GetClientTeam(player));
	int iEligibleTeam = bCross ? GetClientTeam(client) : GetClientTeam(player);
	int iMinEligible  = bCross ? g_iMinEligibleCross : g_iMinEligibleTeam;

	// 人数下限提前拦: 避免玩家走完菜单才被告知人数不足
	int iEligibleHumans = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || IsFakeClient(i)) continue;
		if (GetClientTeam(i) != iEligibleTeam) continue;
		if (i == player) continue;
		iEligibleHumans++;
	}
	if (iMinEligible > 0 && iEligibleHumans < iMinEligible)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]当前模式可参与投票的真人玩家不足{green}%d{default}人，处罚投票已关闭（请联系管理员处理）", iMinEligible);
		return false;
	}

	float fQuorum   = bCross ? g_fQuorumCross : g_fQuorumTeam;
	float fApproval = bCross ? g_fApprovalCross : g_fApprovalTeam;
	char sTeamName[16];
	strcopy(sTeamName, sizeof(sTeamName), (iEligibleTeam == L4D_TEAM_INFECTED) ? "感染者" : "生还者");

	char sTargetName[MAX_NAME_LENGTH];
	GetClientName(player, sTargetName, sizeof(sTargetName));

	char sTargetSteamId[32];
	GetClientAuthId(player, AuthId_Steam2, sTargetSteamId, sizeof(sTargetSteamId));

	char sSteamId[35];
	GetClientAuthId(client, AuthId_Steam2, sSteamId, sizeof(sSteamId));

	// 原生投票界面文本: 是否踢出 xxx?理由:开挂 / 是否强制xxx旁观?理由:开挂
	char sNameEsc[MAX_NAME_LENGTH];
	char sReasonEsc[64];
	EscapePercent(sTargetName, sNameEsc, sizeof(sNameEsc));
	EscapePercent(sReason, sReasonEsc, sizeof(sReasonEsc));

	char sArgument[192];
	if (iAction == PUNISH_KICK)
		Format(sArgument, sizeof(sArgument), "是否踢出 %s?理由:%s", sNameEsc, sReasonEsc);
	else
		Format(sArgument, sizeof(sArgument), "是否强制%s旁观?理由:%s", sNameEsc, sReasonEsc);

	char sPassText[MAX_NAME_LENGTH];
	EscapePercent(sTargetName, sPassText, sizeof(sPassText));

	if (iAction == PUNISH_KICK)
	{
		LogMessage("%N(%s) 发起投票: 踢出 %s(%s), 理由: %s, 类型: %s, 资格队伍: %s", client, sSteamId, sTargetName, sTargetSteamId, sReason, bCross ? "跨队" : "同队", sTeamName);	   //紀錄在log文件
		CPrintToChatAll("[{olive}VOTE{default}]{olive} %N {default}发起投票: {blue}踢出 %s {default}(理由:{olive}%s{default}), 本次为%s处罚, 仅{green}%s队{default}可以参与投票", client, sTargetName, sReason, bCross ? "跨队" : "同队", sTeamName);
		return StartVote(client, kick, sArgument, sPassText, VoteBroadcast_All, BuiltinVoteType_Custom_YesNo, iTargetUid, sTargetName, sTargetSteamId, "", bCross ? VoteScope_VictimTeam : VoteScope_TeamOnly, iEligibleTeam, fQuorum, fApproval);
	}

	LogMessage("%N(%s) 发起投票: 强制玩家 %s 旁观, 理由: %s, 类型: %s, 资格队伍: %s", client, sSteamId, sTargetName, sReason, bCross ? "跨队" : "同队", sTeamName);	   //紀錄在log文件
	CPrintToChatAll("[{olive}VOTE{default}]{olive} %N {default}发起投票: {blue}强制玩家 %s 旁观{default}(理由:{olive}%s{default}), 本次为%s处罚, 仅{green}%s队{default}可以参与投票", client, sTargetName, sReason, bCross ? "跨队" : "同队", sTeamName);
	return StartVote(client, forcespectate, sArgument, sPassText, VoteBroadcast_All, BuiltinVoteType_Custom_YesNo, iTargetUid, sTargetName, sTargetSteamId, "", bCross ? VoteScope_VictimTeam : VoteScope_TeamOnly, iEligibleTeam, fQuorum, fApproval);
}

// 清掉该玩家的处罚菜单/聊天输入状态(断线、换图、放弃菜单、投票已发起时都要清)
void ClearPunishState(int client)
{
	if (client <= 0 || client > MaxClients) return;

	delete g_hReasonInputTimer[client];
	g_hReasonInputTimer[client]	  = null;
	g_iPunishAction[client]		  = PUNISH_NONE;
	g_iPunishTargetUserId[client] = 0;
}

// 更换地图
public Action Command_VotemapsMenu(int client, int args)
{
	if (g_bEnable && VotensMapE_D)
	{
		if (!TestVoteDelay(client)) return Plugin_Handled;

		Menu menu = new Menu(MapMenuHandler);
		menu.SetTitle("请选择你要更换地图");
		if (game_l4d2)
		{
			menu.AddItem("c1m1_hotel", "死亡中心 C1");
			menu.AddItem("c2m1_highway", "黑色嘉年华 C2");
			menu.AddItem("c3m1_plankcountry", "沼泽激战 C3");
			menu.AddItem("c4m1_milltown_a", "暴风骤雨 C4");
			menu.AddItem("c5m1_waterfront", "教区 C5");
			menu.AddItem("c6m1_riverbank", "短暂时刻 C6");
			menu.AddItem("c7m1_docks", "牺牲 C7");
			menu.AddItem("c8m1_apartment", "毫不留情 C8");
			menu.AddItem("c9m1_alleys", "坠机险途 C9");
			menu.AddItem("c10m1_caves", "死亡丧钟 C10");
			menu.AddItem("c11m1_greenhouse", "寂静时分 C11");
			menu.AddItem("c12m1_hilltop", "血腥收获 C12");
			menu.AddItem("c13m1_alpinecreek", "刺骨寒溪 C13");
			menu.AddItem("c14m1_junkyard", "背水一战 C14");
		}
		else
		{
			menu.AddItem("l4d_vs_hospital01_apartment", "毫不留情 No Mercy");
			menu.AddItem("l4d_garage01_alleys", "坠机险途 Crash Course");
			menu.AddItem("l4d_vs_smalltown01_caves", "死亡丧钟 Death Toll");
			menu.AddItem("l4d_vs_airport01_greenhouse", "寂静时分 Dead Air");
			menu.AddItem("l4d_vs_farm01_hilltop", "血腥收获 Bloody Harvest");
			menu.AddItem("l4d_river01_docks", "牺牲 The Sacrifice");
		}
		menu.ExitBackButton = true;
		menu.ExitButton = true;
		menu.Display(client, MENU_TIME);

		return Plugin_Handled;
	}
	else if (!g_bEnable || !VotensMapE_D)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]官图投票已禁止,请使用自带投票");
	}
	return Plugin_Handled;
}

public Action Command_Votemaps2Menu(int client, int args)
{
	if (g_bEnable && VotensMap2E_D)
	{
		if (!TestVoteDelay(client)) return Plugin_Handled;

		Menu menu = new Menu(MapMenuHandler);
		menu.SetTitle("▲ 选择三方图 <%d map%s>", g_iCount, ((g_iCount > 1) ? "s" : ""));
		for (int i = 0; i < g_iCount; i++)
		{
			menu.AddItem(g_sMapinfo[i], g_sMapname[i]);
		}

		menu.ExitBackButton = true;
		menu.ExitButton = true;
		menu.Display(client, MENU_TIME);

		return Plugin_Handled;
	}
	else if (!g_bEnable || !VotensMap2E_D)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]三方图投票已禁止,请使用自带投票");
	}
	return Plugin_Handled;
}

public int MapMenuHandler(Menu menu, MenuAction action, int client, int itemNum)
{
	if (action == MenuAction_Select)
	{
		if (!TestVoteDelay(client) || !CanStartVotes(client)) return 0;
		char info[PLATFORM_MAX_PATH], name[MAX_NAME_LENGTH];
		menu.GetItem(itemNum, info, sizeof(info), _, name, sizeof(name));
		DisplayVoteMapsMenu(client, info, name);
	}
	else if (action == MenuAction_Cancel)
	{
		if (itemNum == MenuCancel_ExitBack)
		{
			FakeClientCommand(client, "votes");
		}
	}
	else if (action == MenuAction_End)
	{
		delete menu;
	}

	return 0;
}

void DisplayVoteMapsMenu(int client, const char[] votesmaps, const char[] votesmapsname)
{
	if (!TestVoteDelay(client)) return;
	if (!CanStartVotes(client)) return;

	char SteamId[35];
	GetClientAuthId(client, AuthId_Steam2, SteamId, sizeof(SteamId));
	LogMessage("%N(%s) 发起投票: 更换地图 %s", client, SteamId, votesmapsname);	   //紀錄在log文件

	CPrintToChatAll("[{olive}VOTE{default}]{olive} %N {default}发起投票: {blue}更换地图%s{default}, 只有游戏中的玩家才能参与投票", client, votesmapsname);
	char sArgument[128], sPassText[MAX_NAME_LENGTH];
	// 使用游戏原生 ChgCampaign 投票类型: 官方投票文案会自行拼出"更换战役", argument 传战役/地图显示名
	EscapeAndFormat(sArgument, sizeof(sArgument), "%s", votesmapsname);
	EscapeAndFormat(sPassText, sizeof(sPassText), "%s", votesmapsname);
	if (!IsMapValid(votesmaps)) return;
	StartVote(client, map, sArgument, sPassText, VoteBroadcast_NotSpec, BuiltinVoteType_ChgCampaign, 0, "", "", votesmaps);
}

// ====================================================
// votesmap <地图名|战役序号|关键字> : 直接发起更换到指定地图的投票
// ====================================================
// 用途: l4d2_callvote 接管游戏内置的 changemission / changechapter 投票时, 把内置投票带上来的
//       参数换成真实地图名, 再走这里既有的发起链路(TestVoteDelay / CanStartVotes / 日志 /
//       广播范围 / map 投票 + 通过后 5 秒 changelevel), 而不是只丢给玩家一个菜单.
// 参数形态(三种都收):
//   1) 章节/地图名: c2m3_coaster / l4d_vs_hospital01_apartment   -> 直接用
//   2) 战役序号:   "5" 或 "C5" 或 "#L4D360UI_CampaignName_C5"     -> 查战役表取第一章
//   3) 关键字:     hotel / highway / hospital / garage ...        -> 在战役表里模糊找
public Action Command_VotesMap(int client, int args)
{
	if (client == 0)
		return Plugin_Handled;

	if (!g_bEnable || (!VotensMapE_D && !VotensMap2E_D))
	{
		CPrintToChat(client, "[{olive}VOTE{default}]地图投票已被服务器禁用");
		return Plugin_Handled;
	}

	char sArg[PLATFORM_MAX_PATH];
	sArg[0] = '\0';
	if (args >= 1)
		GetCmdArg(1, sArg, sizeof(sArg));

	char sMap[PLATFORM_MAX_PATH];
	char sLabel[MAX_NAME_LENGTH];
	if (ResolveMapArgument(sArg, sMap, sizeof(sMap), sLabel, sizeof(sLabel)))
	{
		//官图 / 三方图分别受 l4d_VotensmapED / l4d_Votensmap2ED 控制, 和菜单入口保持一致
		if (IsOfficialCampaignMap(sMap) && !VotensMapE_D)
		{
			CPrintToChat(client, "[{olive}VOTE{default}]官图投票已被服务器禁用");
			return Plugin_Handled;
		}
		if (!IsOfficialCampaignMap(sMap) && !VotensMap2E_D)
		{
			CPrintToChat(client, "[{olive}VOTE{default}]三方图投票已被服务器禁用");
			return Plugin_Handled;
		}

		//复用既有链路: 冷却 / 人数 / 投票进行中判断 / 记录日志 / 投票界面参数都在这里
		DisplayVoteMapsMenu(client, sMap, sLabel);
		return Plugin_Handled;
	}

	//解析不出来(没带参数 / 不是服务器上真实存在且在白名单里的图) -> 退回插件自己的地图菜单
	if (sArg[0] != '\0')
		CPrintToChat(client, "[{olive}VOTE{default}]无法识别地图 {blue}%s{default}, 请在弹出的菜单里选择", sArg);
	else
		CPrintToChat(client, "[{olive}VOTE{default}]请选择要更换的地图");

	if (VotensMapE_D)
		Command_VotemapsMenu(client, 0);
	else
		Command_Votemaps2Menu(client, 0);

	return Plugin_Handled;
}

//把内置投票的参数解析成真实地图名. 成功返回 true 并填 sOutMap / sOutLabel(投票界面显示名).
bool ResolveMapArgument(const char[] sRaw, char[] sOutMap, int iMapLen, char[] sOutLabel, int iLabelLen)
{
	char sArg[PLATFORM_MAX_PATH];
	strcopy(sArg, sizeof(sArg), sRaw);
	TrimString(sArg);
	if (sArg[0] == '\0')
		return false;

	//1)完整地图名 / 章节地图名: changechapter c2m3_coaster 走这里
	if (IsMapAllowed(sArg))
	{
		strcopy(sOutMap, iMapLen, sArg);
		if (!FindCampaignByMap(sArg, sOutLabel, iLabelLen))
			strcopy(sOutLabel, iLabelLen, sArg);
		return true;
	}

	//2)剥掉内置投票的本地化前缀和分隔符, 并归一化引擎任务代号:
	//   #L4D360UI_CampaignName_C5 -> C5 ; L4D2C5(引擎 ChangeMission 传的 mission 代号) -> 5
	char sTail[MAX_NAME_LENGTH];
	strcopy(sTail, sizeof(sTail), sArg);
	int iPos = StrContains(sTail, "CampaignName", false);
	if (iPos >= 0)
	{
		//CampaignName 这一段的长度是 12, 后面可能还跟着 '_' / '#' / '-' 等分隔符
		char sRest[MAX_NAME_LENGTH];
		strcopy(sRest, sizeof(sRest), sTail[iPos + 12]);
		strcopy(sTail, sizeof(sTail), sRest);
	}

	//去掉 token 前面的分隔符: "_C5" -> "C5", "#5" -> "5"
	int iSkip = 0;
	while (sTail[iSkip] == '_' || sTail[iSkip] == '#' || sTail[iSkip] == '-' || sTail[iSkip] == ' ' || sTail[iSkip] == '\t')
	{
		iSkip++;
	}
	if (iSkip > 0)
	{
		char sRest[MAX_NAME_LENGTH];
		strcopy(sRest, sizeof(sRest), sTail[iSkip]);
		strcopy(sTail, sizeof(sTail), sRest);
	}

	TrimString(sTail);

	//内置 ChangeMission 投票带上来的是引擎 mission 代号 L4D2C5(大小写不定), 去掉前缀当战役序号用
	if (StrContains(sTail, "L4D2C", false) == 0)
	{
		char sRest[MAX_NAME_LENGTH];
		strcopy(sRest, sizeof(sRest), sTail[5]);
		strcopy(sTail, sizeof(sTail), sRest);
		TrimString(sTail);
	}

	//3)战役序号: 纯数字 或 C5 / c5
	int iIndex = -1;
	if (IsAllDigits(sTail))
		iIndex = StringToInt(sTail);
	else if ((sTail[0] == 'c' || sTail[0] == 'C') && IsAllDigits(sTail[1]))
		iIndex = StringToInt(sTail[1]);

	if (iIndex > 0 && iIndex <= g_iCampaignTableCount)
	{
		strcopy(sOutMap, iMapLen, g_sCampaignStart[iIndex - 1]);
		strcopy(sOutLabel, iLabelLen, g_sCampaignLabel[iIndex - 1]);
		return IsMapAllowed(sOutMap);
	}

	//4)关键字: 至少 3 个字符才做模糊匹配, 免得单个字母乱命中
	if (strlen(sTail) >= 3)
	{
		for (int i = 0; i < g_iCampaignTableCount; i++)
		{
			if (StrContains(g_sCampaignStart[i], sTail, false) == -1
				&& StrContains(g_sCampaignLabel[i], sTail, false) == -1)
			{
				continue;
			}

			strcopy(sOutMap, iMapLen, g_sCampaignStart[i]);
			strcopy(sOutLabel, iLabelLen, g_sCampaignLabel[i]);
			return IsMapAllowed(sOutMap);
		}
	}

	//5)三方图列表: 地图名或显示名
	for (int i = 0; i < g_iCount; i++)
	{
		if (!StrEqual(g_sMapinfo[i], sTail, false) && !StrEqual(g_sMapname[i], sTail, false))
			continue;

		strcopy(sOutMap, iMapLen, g_sMapinfo[i]);
		strcopy(sOutLabel, iLabelLen, g_sMapname[i]);
		return IsMapAllowed(sOutMap);
	}

	return false;
}

//地图白名单: 必须真实存在(IsMapValid) + 属于官图章节 或 三方图列表里登记过的图
bool IsMapAllowed(const char[] sMap)
{
	if (sMap[0] == '\0')
		return false;

	//存在性: 引擎确认台服上真有这张图
	if (!IsMapValid(sMap))
		return false;

	if (IsOfficialCampaignMap(sMap))
		return true;

	for (int i = 0; i < g_iCount; i++)
	{
		if (StrEqual(g_sMapinfo[i], sMap, false))
			return true;
	}

	return false;
}

//官方战役章节图: L4D2 = c<战役号>m<章节号>_xxx 且战役号在战役表范围内; L4D1 = l4d 前缀
bool IsOfficialCampaignMap(const char[] sMap)
{
	if (sMap[0] == '\0')
		return false;

	if (game_l4d2)
	{
		if (sMap[0] != 'c' && sMap[0] != 'C')
			return false;

		int iPos = 1;
		int iNum = 0;
		while (IsCharNumeric(sMap[iPos]))
		{
			iNum = iNum * 10 + (sMap[iPos] - '0');
			iPos++;
		}

		if (iNum <= 0 || iNum > g_iCampaignTableCount)
			return false;

		if (sMap[iPos] != 'm' && sMap[iPos] != 'M')
			return false;

		iPos++;
		if (!IsCharNumeric(sMap[iPos]))
			return false;

		return true;
	}

	//L4D1: 官方图都以 l4d 开头(含 l4d_vs_ 对战版), 章节号写在地图名里
	return (strncmp(sMap, "l4d", 3, false) == 0);
}

//在战役表里按"第一章地图名"反查菜单显示名
bool FindCampaignByMap(const char[] sMap, char[] sLabel, int iLabelLen)
{
	for (int i = 0; i < g_iCampaignTableCount; i++)
	{
		if (!StrEqual(g_sCampaignStart[i], sMap, false))
			continue;

		strcopy(sLabel, iLabelLen, g_sCampaignLabel[i]);
		return true;
	}

	return false;
}

//是否全由数字组成
bool IsAllDigits(const char[] sText)
{
	if (sText[0] == '\0')
		return false;

	for (int i = 0; sText[i] != '\0'; i++)
	{
		if (!IsCharNumeric(sText[i]))
			return false;
	}

	return true;
}

//战役表: 顺序必须和游戏内战役菜单一致(内置投票传的是菜单序号),
//条目和 Command_VotemapsMenu 里的菜单项一一对应.
void BuildCampaignTable()
{
	g_iCampaignTableCount = 0;

	if (game_l4d2)
	{
		AddCampaignEntry("c1m1_hotel", "死亡中心 C1");
		AddCampaignEntry("c2m1_highway", "黑色嘉年华 C2");
		AddCampaignEntry("c3m1_plankcountry", "沼泽激战 C3");
		AddCampaignEntry("c4m1_milltown_a", "暴风骤雨 C4");
		AddCampaignEntry("c5m1_waterfront", "教区 C5");
		AddCampaignEntry("c6m1_riverbank", "短暂时刻 C6");
		AddCampaignEntry("c7m1_docks", "牺牲 C7");
		AddCampaignEntry("c8m1_apartment", "毫不留情 C8");
		AddCampaignEntry("c9m1_alleys", "坠机险途 C9");
		AddCampaignEntry("c10m1_caves", "死亡丧钟 C10");
		AddCampaignEntry("c11m1_greenhouse", "寂静时分 C11");
		AddCampaignEntry("c12m1_hilltop", "血腥收获 C12");
		AddCampaignEntry("c13m1_alpinecreek", "刺骨寒溪 C13");
		AddCampaignEntry("c14m1_junkyard", "背水一战 C14");
	}
	else
	{
		AddCampaignEntry("l4d_vs_hospital01_apartment", "毫不留情 No Mercy");
		AddCampaignEntry("l4d_garage01_alleys", "坠机险途 Crash Course");
		AddCampaignEntry("l4d_vs_smalltown01_caves", "死亡丧钟 Death Toll");
		AddCampaignEntry("l4d_vs_airport01_greenhouse", "寂静时分 Dead Air");
		AddCampaignEntry("l4d_vs_farm01_hilltop", "血腥收获 Bloody Harvest");
		AddCampaignEntry("l4d_river01_docks", "牺牲 The Sacrifice");
	}
}

void AddCampaignEntry(const char[] sMap, const char[] sLabel)
{
	if (g_iCampaignTableCount < 0 || g_iCampaignTableCount >= MAX_CAMPAIGN_TABLE)
		return;

	strcopy(g_sCampaignStart[g_iCampaignTableCount], MAX_NAME_LENGTH, sMap);
	strcopy(g_sCampaignLabel[g_iCampaignTableCount], MAX_NAME_LENGTH, sLabel);
	g_iCampaignTableCount++;
}

// ====================================================
// 管理员命令: 重置地图 (带倒计时)
// ====================================================
public Action CommandRestartMap(int client, int args)
{
	if (!isMapRestartPending)
	{
		CPrintToChatAll("[{olive}VOTE{default}]地图将在{green}%d{default}秒后重置", READY_RESTART_MAP_DELAY + 1);
		RestartMapDelayed();
	}
	return Plugin_Handled;
}

void RestartMapDelayed()
{
	if (MapCountdownTimer == INVALID_HANDLE)
	{
		PrintHintTextToAll("请准备!\n地图将在 %d 秒后重置", READY_RESTART_MAP_DELAY + 1);
		isMapRestartPending = true;
		MapRestartDelay		= READY_RESTART_MAP_DELAY;
		MapCountdownTimer	= CreateTimer(1.0, timerRestartMap, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
	}
}

public Action timerRestartMap(Handle timer)
{
	if (MapRestartDelay == 0)
	{
		MapCountdownTimer = INVALID_HANDLE;
		RestartMapNow();
		return Plugin_Stop;
	}
	else
	{
		PrintHintTextToAll("请准备!\n地图将在 %d 秒后重置", MapRestartDelay);
		EmitSoundToAll("buttons/blip1.wav", _, SNDCHAN_AUTO, SNDLEVEL_NORMAL, SND_NOFLAGS, 0.5);
		MapRestartDelay--;
	}
	return Plugin_Continue;
}

void RestartMapNow()
{
	isMapRestartPending = false;
	char currentMap[256];
	GetCurrentMap(currentMap, 256);
	ServerCommand("changelevel %s", currentMap);
}

// ====================================================
// 投票通过后执行
// ====================================================
public Action COLD_DOWN(Handle timer, int generation)
{
	g_hActionTimer = null;
	if (!g_bVoteBusy || g_bMapEnding || generation != g_iVoteGeneration) return Plugin_Stop;
	switch (g_ActiveVote.type)
	{
		case hp:
		{
			AnyHp();
			LogMessage("全体回血通过");
		}
		case alltalk:
		{
			ServerCommand("sv_alltalk 1");
			LogMessage("开启全体语音通过");
		}
		case alltalk2:
		{
			ServerCommand("sv_alltalk 0");
			LogMessage("关闭全体语音通过");
		}
		case restartmap:
		{
			RestartMapDelayed();
			LogMessage("重置地图通过");
		}
		case map:
		{
			// 执行换图前检测: 地图已过关、服务器即将切换下一关时, 不切换投票的地图
			if (IsLevelAdvancingToNextMap())
			{
				CPrintToChatAll("[{olive}VOTE{default}]{green}当前地图已过关, 即将切换下一关{default}, 已取消更换地图");
				ReportMapChangeSkipped();
				ClearVoteExecution();
				return Plugin_Stop;
			}
			g_hMapTimer = CreateTimer(5.0, Changelevel_Map, generation, TIMER_FLAG_NO_MAPCHANGE);
			CPrintToChatAll("[{olive}VOTE{default}]{green}5{default}秒后将切换地图为{blue}%s", g_ActiveVote.mapDisplay);
			LogMessage("更换地图 %s %s 通过", g_ActiveVote.mapName, g_ActiveVote.mapDisplay);
			return Plugin_Stop;
		}
        case kick:
        {
            int player = GetClientOfUserId(g_ActiveVote.targetUserId);
            if (player > 0 && IsClientInGame(player) && HasAccess(player, g_sKickImmueAccesslvl))
                CPrintToChatAll("[{olive}VOTE{default}]该玩家目前拥有免踢权限，已取消处罚");
            else
            {
                CPrintToChatAll("[{olive}VOTE{default}]%s 已被投票踢出!", g_ActiveVote.targetName);
                if (player > 0 && IsClientInGame(player)) KickClient(player, "你已被投票踢出");
                if (g_ActiveVote.targetSteamId[0] != '\0')
                    ServerCommand("sm_addban 5 \"%s\" \"你已被投票踢出\"", g_ActiveVote.targetSteamId);
            }
        }
        case forcespectate:
        {
            int player = GetClientOfUserId(g_ActiveVote.targetUserId);
            if (player > 0 && IsClientInGame(player) && !HasAccess(player, g_sKickImmueAccesslvl))
            {
                ClearSpectatePenalty(player);
                ChangeClientTeam(player, L4D_TEAM_SPECTATE);
                g_iSpectatePenaltyCounter[player] = g_ActiveVote.penaltySeconds;
                if (g_iSpectatePenaltyCounter[player] > 0)
                    g_hPenaltyTimer[player] = CreateTimer(1.0, Timer_forcespectate, g_ActiveVote.targetUserId, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
                CPrintToChatAll("[{olive}VOTE{default}]玩家%s已被强制旁观!", g_ActiveVote.targetName);
            }
        }

		case settank:
		{
			ApplySetTankVote();
		}
		case forcedellobby:
		{
			L4D_LobbyUnreserve();
			LogMessage("删除匹配大厅通过");
		}
		case hud:
		{
			ServerCommand("sm_hud");
			LogMessage("开关顶部HUD通过");
		}
		case forcestartgame:
		{
			if (!IsGameLive())
			{
				// 服务端控制台执行, 不依赖发起投票的玩家是否还在线.
				CPrintToChatAll("[{olive}VOTE{default}]强制开始游戏通过，由服务器执行 sm_fs（不会提升任何玩家的权限）。");
				ServerCommand("sm_fs");
				LogMessage("强制开始游戏通过");
			}
			else
			{
				CPrintToChatAll("[{olive}VOTE{default}]对局已开始!无需强制启动游戏!");
			}
		}
	}

	ClearVoteExecution();
	return Plugin_Stop;
}

public Action Changelevel_Map(Handle timer, int generation)
{
	g_hMapTimer = null;
	if (!g_bVoteBusy || g_bMapEnding || generation != g_iVoteGeneration) return Plugin_Stop;
	// 5秒等待期间地图过关(例如幸存者刚关上终点安全室的门) -> 放弃换图, 让服务器正常进入下一关
	if (IsLevelAdvancingToNextMap())
	{
		CPrintToChatAll("[{olive}VOTE{default}]{green}当前地图已过关, 即将切换下一关{default}, 已取消更换地图");
		ReportMapChangeSkipped();
		ClearVoteExecution();
		return Plugin_Stop;
	}

	if (IsMapValid(g_ActiveVote.mapName)) ServerCommand("changelevel %s", g_ActiveVote.mapName);
	ClearVoteExecution();
	return Plugin_Stop;
}

public Action Timer_forcespectate(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (client <= 0) return Plugin_Stop;
    if (g_hPenaltyTimer[client] != timer) return Plugin_Stop;
    if (!IsClientInGame(client) || IsFakeClient(client))
    {
        g_hPenaltyTimer[client] = null;
        g_iSpectatePenaltyCounter[client] = 0;
        g_bSpectateAttempted[client] = false;
        return Plugin_Stop;
    }
    if (g_iSpectatePenaltyCounter[client] <= 0)
    {
        g_hPenaltyTimer[client] = null;
        if (g_bSpectateAttempted[client]) CPrintToChat(client, "[{olive}VOTE{default}]你现在可以按M回到队伍了");
        g_bSpectateAttempted[client] = false;
        return Plugin_Stop;
    }
    if (GetClientTeam(client) > L4D_TEAM_SPECTATE || IsClientIdle(client))
    {
        if (IsClientIdle(client)) L4D_TakeOverBot(client);
        ChangeClientTeam(client, L4D_TEAM_SPECTATE);
        g_bSpectateAttempted[client] = true;
        CPrintToChat(client, "[{olive}VOTE{default}]你已被投票强制旁观! 等待 %d 秒后重新回到游戏.", g_iSpectatePenaltyCounter[client]);
    }
    g_iSpectatePenaltyCounter[client]--;
    return Plugin_Continue;
}

// 全体回血
void AnyHp()
{
	int flags = GetCommandFlags("give");
	SetCommandFlags("give", flags & ~FCVAR_CHEAT);
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && GetClientTeam(i) == 2 && IsPlayerAlive(i))
		{
			FakeClientCommand(i, "give health");
			SetEntityHealth(i, MaxHealth);
		}
	}
	SetCommandFlags("give", flags);
}

// 锁队 + novotes 期间由队伍还原插件决定是否禁止发起投票。
// native 是可选依赖: 插件不存在或尚未加载时必须安全返回 false。
bool IsTeamShuffleVoteBlocked()
{
	return GetFeatureStatus(FeatureType_Native, "L4D2_FixTeamShuffle_IsVoteBlocked") == FeatureStatus_Available
		&& L4D2_FixTeamShuffle_IsVoteBlocked();
}

// ====================================================
// 投票延迟
// ====================================================
// bIgnoreCooldown: 冷却豁免(目前只给"设置谁玩坦克"选中的人用), 跳过冷却判定,
// 但前面的锁队/旁观等合法性检查照旧.
bool TestVoteDelay(int client, bool bIgnoreCooldown = false)
{
	if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client)) return false;
	if (IsTeamShuffleVoteBlocked())
	{
		CPrintToChat(client, "[{olive}VOTE{default}]队伍正在还原并被锁定，期间禁止发起投票，请等待还原完成");
		return false;
	}
	if (GetClientTeam(client) < 2) { CPrintToChat(client, "[{olive}VOTE{default}]旁观无法发起投票"); return false; }
	if (bIgnoreCooldown) return true;
	int delay = CheckVoteDelay();
	if (delay > 0)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]你必须等待{red}%i{default}秒后再发起投票!", delay);
		return false;
	}

	delay = CheckBuiltinVoteDelay();
	if (delay > 0)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]你必须等待{red}%i{default}秒后再发起投票!", delay);
		return false;
	}

	delay = g_votedelay;
	if (delay > 0)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]你必须等待{red}%i{default}秒后再发起投票!", delay);
		return false;
	}
	return true;
}

bool CanStartVotes(int client)
{
	if (!g_bEnable) return false;
	if (g_bMapEnding || g_bVoteBusy || isMapRestartPending) { CPrintToChat(client, "[{olive}VOTE{default}]已有投票或通过后的操作正在进行中"); return false; }
	if (IsBuiltinVoteInProgress())
	{
		CPrintToChat(client, "[{olive}VOTE{default}]已经有了一个投票正在进行中");
		return false;
	}

	int iNumPlayers;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || IsFakeClient(i) || !IsClientConnected(i)) continue;
		iNumPlayers++;
	}
	if (iNumPlayers < g_iCvarPlayerLimit)
	{
		CPrintToChat(client, "[{olive}VOTE{default}]无法发起投票。需要{red}%d{default}个玩家", g_iCvarPlayerLimit);
		return false;
	}
	return true;
}

public Action Timer_VoteDelay(Handle timer, any client)
{
	if (timer != g_hCooldownTimer) return Plugin_Stop;
	g_votedelay--;
	if (g_votedelay <= 0)
	{
		g_hCooldownTimer = null;
		return Plugin_Stop;
	}
	return Plugin_Continue;
}

// ====================================================
// 三方图列表
// ====================================================
void ParseCampaigns()
{
	g_iCount = 0;
	Handle g_kvCampaigns = CreateKeyValues("VoteCustomCampaigns");

	char sPath[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, sPath, sizeof(sPath), "data/VoteCustomCampaigns.txt");

	if (!FileToKeyValues(g_kvCampaigns, sPath))
	{
		LogError("[VCC] File not found: %s", sPath);
		CloseHandle(g_kvCampaigns);
		return;
	}

	if (!KvGotoFirstSubKey(g_kvCampaigns))
	{
		LogError("[VCC] File can't read: you dumb noob!");
		CloseHandle(g_kvCampaigns);
		return;
	}

	for (int i = 0; i < MAX_CAMPAIGN_LIMIT; i++)
	{
		KvGetString(g_kvCampaigns, "mapinfo", g_sMapinfo[i], sizeof(g_sMapinfo[]));
		KvGetString(g_kvCampaigns, "mapname", g_sMapname[i], sizeof(g_sMapname[]));

		g_iCount = i + 1;
		if (!KvGotoNextKey(g_kvCampaigns))
		{
			g_iCount = ++i;
			break;
		}
	}
	CloseHandle(g_kvCampaigns);
}

// ====================================================
// 权限判断
// ====================================================
bool HasAccess(int client, char[] g_sAcclvl)
{
	if (client <= 0 || !IsClientInGame(client))
		return false;

	// no permissions set
	if (strlen(g_sAcclvl) == 0)
		return true;

	else if (StrEqual(g_sAcclvl, "-1"))
		return false;

	// check permissions
	int iFlag = GetUserFlagBits(client);
	if (iFlag & ReadFlagString(g_sAcclvl) || iFlag & ADMFLAG_ROOT)
	{
		return true;
	}

	return false;
}

bool IsClientIdle(int client)
{
	if (GetClientTeam(client) != 1)
		return false;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && IsFakeClient(i) && GetClientTeam(i) == 2 && IsPlayerAlive(i))
		{
			if (HasEntProp(i, Prop_Send, "m_humanSpectatorUserID"))
			{
				if (GetClientOfUserId(GetEntProp(i, Prop_Send, "m_humanSpectatorUserID")) == client)
					return true;
			}
		}
	}
	return false;
}
