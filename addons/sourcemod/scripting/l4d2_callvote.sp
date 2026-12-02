/*
 *	v2.1.0 (apples1949)
 *
 *	1:修复"服务器投票插件当前不可用"的误判(内置换图/踢人/全体语音全部被拦掉).
 *	   - v2.0.0 的后端探测同时要求 LibraryExists("votes_applemod") 和 votesmap 命令,
 *	     这两个都只有新版 votes_applemod 才有; 服务器上跑旧版(只有 votesmapsmenu /
 *	     votesmaps2menu / voteskick / votesalltalk*, 也没有 RegPluginLibrary)时两个探测
 *	     都失败, 于是所有内置投票都被当成"后端不可用"直接吃掉.
 *	     现在改成"库名或任一投票命令存在即算就绪", 旧版后端也能正常接管.
 *	   - 旧版 votes_applemod 的 votesmapsmenu / votesmaps2menu 不接受参数, 所以没有
 *	     votesmap 命令时不再硬直发, 退回打开它自己的地图菜单让玩家选; 有 votesmap 才直发.
 *	   - 缺少后端 / 后端版本过旧时在 sourcemod/logs 里各报一次, 写清缺哪个命令, 便于定位.
 *	2:依赖加载顺序: votes_applemod(后端)必须先于 l4d2_callvote 加载,
 *	   cfg/cfgogl/<模式>/shared_plugins*.cfg 里的加载行已调到它前面.
 *	3:内置换图带上来的引擎任务代号(L4D2C5 / #L4D360UI_CampaignName_C5)在 votes_applemod
 *	   的 votesmap 里做归一化, 这里只负责原样转发.
 *	4:保留 v2.0.0 的接管规则: 全体语音/踢人/换图转交; 重置地图/返回大厅强制阻止;
 *	   难度投票拦截; 防递归 + 防刷.
 *
 *	v2.0.0 (apples1949)
 *
 *	1:接管游戏内置投票, 转交 votes_applemod 处理(原来的版本只是全部拦掉).
 *	   - 全体语音 (changealltalk)          -> votes_applemod 的投票.内置那个是"切换", 这里按当前
 *	                                          sv_alltalk 选择 开启(votesalltalk) / 关闭(votesalltalk2)
 *	   - 更换地图 (changemission / changechapter) -> votes_applemod 的 votesmap <地图名>, 直接发起
 *	                                          对应地图的投票; 内置投票没带地图名/名字认不出来时,
 *	                                          退回打开插件自己的地图菜单, 不堵死玩家
 *	   - 踢出玩家 (kick)                    -> 只打开 votes_applemod 的选人菜单, 不预选内置投票带上来的目标
 *	   - 其余(changedifficulty) -> 继续拦截, 但提示改成"已由服务器投票系统接管"
 *	   - restartgame(重置地图) / returntolobby(返回大厅) -> **一律阻止**, 不转交也不放给引擎;
 *	     对应 cvar 仅为兼容旧 cfg 保留, 已不生效(见第 5 条)
 *	2:l4d2_enabled_change_alltalk / _change_chapter / _change_mission / _change_playerkick
 *	   默认值改成 1(接管生效); _restartgame / _returntolobby / _change_difficulty 保持 0(拦截).
 *	   =0 时仍然是原来的"已禁用"提示, =1 时转交服务器投票插件.
 *	3:防递归 + 防刷: 转交期间置 g_bForwarding[client], 转交出去的命令若又绕回 callvote 直接放行;
 *	   同一玩家 2 秒内重复 callvote 只处理第一次.
 *	4:votes_applemod 未加载 / builtinvotes 扩展不可用 -> 退回原来的"已禁用"提示, 不会放给引擎原生投票.
 *
 */
#pragma semicolon 1				//添加结束符.
#pragma newdecls required		//强制新语法.
#include <sourcemod>				//加载函数库.
#define PLUGIN_VERSION		"2.1.0"	//定义插件版本.

//同一玩家在这段时间内重复 callvote 只处理第一次(防刷/连点).
#define CALLVOTE_SPAM_WINDOW	2.0
//定义全局变量.
//g_iChangeRestartGame / g_iChangeReturnTolobby 已删除: 这两类投票一律阻止, 不再读 cvar.
int    g_iChangeAlltalk, g_iChangeChapter, g_iChangeDifficulty, g_iChangeMission, g_iChangePlayerKick;
ConVar g_hChangeAlltalk, g_hChangeChapter, g_hChangeDifficulty, g_hChangeMission, g_hChangePlayerKick, g_hChangeRestartGame, g_hChangeReturnTolobby;

float  g_fLastCallvote[MAXPLAYERS + 1];		//上次处理 callvote 的时刻, 0=没有
bool   g_bForwarding[MAXPLAYERS + 1];		//正在把投票转交 votes_applemod, 期间不再接管(防递归)

//诊断日志只在 sourcemod/logs 里各报一次, 免得玩家一投票就刷屏.
bool   g_bLoggedMissingBackend;				//没找到投票后端
bool   g_bLoggedNoVotesMap;					//后端在, 但没有 votesmap 直发命令(版本过旧)

//定义插件信息.
public Plugin myinfo =  
{
	name = "l4d2_callvote",
	author = "apples1949",
	description = "接管游戏自带的投票功能,转交 votes_applemod 处理.",
	version = PLUGIN_VERSION,
	url = "N/A"
};

//插件开始.
public void OnPluginStart()
{
	//1=接管并转交服务器投票插件, 0=直接拦截(原来的"已禁用"提示).
	//接管生效的几项默认 1; 服务器投票插件没有对应投票的项保持 0.
	g_hChangeAlltalk		= CreateConVar("l4d2_enabled_change_alltalk", "1", "内置投票接管: 全体语音. 1=转交服务器投票插件, 0=拦截.");
	g_hChangeChapter		= CreateConVar("l4d2_enabled_change_chapter", "1", "内置投票接管: 更换章节. 1=转交服务器投票插件(改发起对应地图投票), 0=拦截.");
	g_hChangeDifficulty		= CreateConVar("l4d2_enabled_change_difficulty", "0", "内置投票接管: 更改难度. 1=只提示难度由服务器管理, 0=拦截.");
	g_hChangeMission		= CreateConVar("l4d2_enabled_change_mission", "1", "内置投票接管: 开始新图. 1=转交服务器投票插件(改发起对应地图投票), 0=拦截.");
	g_hChangePlayerKick		= CreateConVar("l4d2_enabled_change_playerkick", "1", "内置投票接管: 踢出玩家. 1=打开服务器投票插件的选人菜单, 0=拦截.");
	g_hChangeRestartGame	= CreateConVar("l4d2_enabled_change_restartgame", "0", "「重置地图」内置投票: 已强制阻止(0/1 都不再转交, 本 cvar 仅为兼容旧 cfg 保留).");
	g_hChangeReturnTolobby	= CreateConVar("l4d2_enabled_change_returntolobby", "0", "「返回大厅」内置投票: 已强制阻止(0/1 都不再转交, 本 cvar 仅为兼容旧 cfg 保留).");
	
	g_hChangeAlltalk.AddChangeHook(ConVarChangedHook);
	g_hChangeChapter.AddChangeHook(ConVarChangedHook);
	g_hChangeDifficulty.AddChangeHook(ConVarChangedHook);
	g_hChangeMission.AddChangeHook(ConVarChangedHook);
	g_hChangePlayerKick.AddChangeHook(ConVarChangedHook);
	g_hChangeRestartGame.AddChangeHook(ConVarChangedHook);
	g_hChangeReturnTolobby.AddChangeHook(ConVarChangedHook);
	
	//AutoExecConfig(true, "l4d2_callvote");//生成指定文件名的CFG.
	AddCommandListener(Listener_CallVote, "callvote");
}

//地图开始.
public void OnMapStart()
{
	GetConVarChange();

	//换图后玩家索引会复用, 防刷/防递归状态必须清掉
	for (int i = 0; i <= MaxClients; i++)
	{
		g_fLastCallvote[i] = 0.0;
		g_bForwarding[i] = false;
	}
}

//玩家断线时清状态, 避免索引复用后带着旧的冷却时间.
public void OnClientDisconnect(int client)
{
	if (client <= 0 || client > MaxClients)
		return;

	g_fLastCallvote[client] = 0.0;
	g_bForwarding[client] = false;
}

//参数更改回调.
void ConVarChangedHook(ConVar convar, const char[] oldValue, const char[] newValue)
{
	GetConVarChange();
}

//赋值到全局变量.
void GetConVarChange()
{
	g_iChangeAlltalk = g_hChangeAlltalk.IntValue;
	g_iChangeChapter = g_hChangeChapter.IntValue;
	g_iChangeDifficulty = g_hChangeDifficulty.IntValue;
	g_iChangeMission = g_hChangeMission.IntValue;
	g_iChangePlayerKick = g_hChangePlayerKick.IntValue;
	//g_iChangeRestartGame / g_iChangeReturnTolobby 不再赋值: 这两类投票一律阻止.
}

//监听回调.
Action Listener_CallVote(int client, const char[] command, int args)
{
	//服务器控制台发起的投票不接管, 交回引擎.
	if (client <= 0)
		return Plugin_Continue;

	if (!IsValidClient(client) || IsFakeClient(client))
		return Plugin_Continue;

	//我们自己转交出去的命令如果又绕回 callvote, 必须放行, 否则会死循环.
	if (g_bForwarding[client])
		return Plugin_Continue;

	char Msg[64];
	Msg[0] = '\0';
	GetCmdArg(1, Msg, sizeof(Msg));

	//只敲了 callvote 没带类型: 吃掉并引导用 !votes.
	if (Msg[0] == '\0')
	{
		PrintTag(client, " 请用指令 \x04!votes\x05 打开服务器投票菜单.");
		return Plugin_Handled;
	}

	//防刷: 冷却窗口内重复 callvote 直接吞掉(不再提示).
	float fNow = GetGameTime();
	if (g_fLastCallvote[client] > 0.0 && (fNow - g_fLastCallvote[client]) < CALLVOTE_SPAM_WINDOW)
		return Plugin_Handled;

	g_fLastCallvote[client] = fNow;

	//一.全体语音: 内置那个是"切换", 这里按当前 sv_alltalk 决定发起 开启/关闭 投票.
	if (StrEqual(Msg, "changealltalk", false))
	{
		if (g_iChangeAlltalk == 0)
			return BlockAsDisabled(client, "全体语音");

		if (!RequireVoteBackend(client))
			return Plugin_Handled;

		ConVar hAlltalk = FindConVar("sv_alltalk");
		bool bAlltalkOn = (hAlltalk != null && hAlltalk.BoolValue);

		//老版 votes_applemod 也有这两个命令, 所以只按命令是否存在做保护.
		if (bAlltalkOn)
		{
			if (!HasVoteCommand("votesalltalk2"))
			{
				PrintTag(client, " 服务器投票插件没有提供\x04关闭全体语音\x05的投票, 请用指令 \x04!votes\x05 查看.");
				return Plugin_Handled;
			}

			ForwardVote(client, "votesalltalk2");
			PrintTag(client, " 已转交服务器投票插件: \x04关闭全体语音\x05 投票.");
		}
		else
		{
			if (!HasVoteCommand("votesalltalk"))
			{
				PrintTag(client, " 服务器投票插件没有提供\x04开启全体语音\x05的投票, 请用指令 \x04!votes\x05 查看.");
				return Plugin_Handled;
			}

			ForwardVote(client, "votesalltalk");
			PrintTag(client, " 已转交服务器投票插件: \x04开启全体语音\x05 投票.");
		}
		return Plugin_Handled;
	}

	//三.踢出玩家: 只打开插件的选人菜单, 不预选内置投票带上来的目标
	//   (那个目标名可能已经改名/已经离开, 由插件菜单重新选更可靠).
	if (StrEqual(Msg, "kick", false))
	{
		if (g_iChangePlayerKick == 0)
			return BlockAsDisabled(client, "踢出玩家");

		if (!RequireVoteBackend(client))
			return Plugin_Handled;

		if (!HasVoteCommand("voteskick"))
		{
			PrintTag(client, " 服务器投票插件没有提供\x04踢出玩家\x05的投票, 请用指令 \x04!votes\x05 查看.");
			return Plugin_Handled;
		}

		ForwardVote(client, "voteskick");
		PrintTag(client, " 已转交服务器投票插件: 请在菜单里选择要\x04踢出\x05的玩家.");
		return Plugin_Handled;
	}

	//二.地图: changemission(换战役) / changechapter(换章节) -> 发起对应地图的投票.
	bool bIsMission = StrEqual(Msg, "changemission", false);
	bool bIsChapter = StrEqual(Msg, "changechapter", false);
	if (bIsMission || bIsChapter)
	{
		if (bIsMission && g_iChangeMission == 0)
			return BlockAsDisabled(client, "开始新图");

		if (bIsChapter && g_iChangeChapter == 0)
			return BlockAsDisabled(client, "更换章节");

		if (!RequireVoteBackend(client))
			return Plugin_Handled;

		char sArg[64];
		sArg[0] = '\0';
		if (args >= 2)
			GetCmdArg(2, sArg, sizeof(sArg));

		CleanVoteArg(sArg);

		//changechapter 如果传的是纯数字(章节号而非地图名), 没法安全换算成地图名
		//(哪张战役的第三章要按当前地图推), 直接退化成开菜单让玩家选, 免得落到别的战役.
		bool bNumericArg = IsNumericString(sArg);

		//新版 votes_applemod 有 votesmap: 把内置投票带上来的参数(章节地图名 / L4D2C5 /
		//#L4D360UI_CampaignName_C5 / 关键字)原样交给它解析+校验, 玩家不用再点一次菜单.
		if (HasVoteCommand("votesmap") && sArg[0] != '\0' && !(bIsChapter && bNumericArg))
		{
			ForwardVote(client, "votesmap \"%s\"", sArg);
			PrintTag(client, " 已转交服务器投票插件: 更换地图 \x04%s\x05.", sArg);
			return Plugin_Handled;
		}

		//走不到直发时退回地图菜单. 注意: 老版 votes_applemod 的 votesmapsmenu /
		//votesmaps2menu 都不接受参数, 所以这里只开菜单, 绝不带参数, 也不再把整类投票判成"不可用".
		if (sArg[0] != '\0' && !HasVoteCommand("votesmap"))
			LogNoDirectMapVoteOnce();

		if (!OpenMapVoteMenu(client))
		{
			PrintTag(client, " 服务器投票插件没有可用的\x04地图菜单\x05, 请用指令 \x04!votes\x05 查看可发起的投票.");
			return Plugin_Handled;
		}

		if (HasVoteCommand("votesmap"))
			PrintTag(client, " 请在弹出的\x04地图菜单\x05里选择要更换的地图.");
		else
			PrintTag(client, " 当前 votes_applemod 没有直发地图投票的命令(版本较旧), 请在弹出的\x04地图菜单\x05里选择.");
		return Plugin_Handled;
	}

	//四.其余内置投票: 有对应投票的就转交, 没有的就说明交给服务器管理.
	//需求: 「重置地图」和「返回大厅」两类投票一律阻止 —— 既不转交给服务器投票插件,
	//也不放给引擎原生投票, 没有 cvar 可以打开(对应 cvar 保留只为兼容旧 cfg, 不再生效).
	if (StrEqual(Msg, "restartgame", false))
	{
		PrintTag(client, " 服务器已禁止发起 \x04重置地图\x05 投票.");
		return Plugin_Handled;
	}

	if (StrEqual(Msg, "returntolobby", false))
	{
		PrintTag(client, " 服务器已禁止发起 \x04返回大厅\x05 投票.");
		return Plugin_Handled;
	}

	if (StrEqual(Msg, "changedifficulty", false))
	{
		if (g_iChangeDifficulty == 0)
			return BlockAsDisabled(client, "更改难度");

		//服务器投票插件没有难度投票, 难度由配置统一管理.
		PrintTag(client, " 难度由服务器配置统一管理, \x04不支持投票更改\x05.");
		return Plugin_Handled;
	}

	//未知的内置投票类型: 一律吃掉, 不给引擎原生投票留口子.
	PrintTag(client, " 该投票已由服务器投票系统接管, 请用指令 \x04!votes\x05 查看可发起的投票.");
	return Plugin_Handled;
}

//=0 时的提示(保留原来的"已禁用"语义).
Action BlockAsDisabled(int client, const char[] sName)
{
	PrintTag(client, " 游戏自带的投票\x04%s\x05已禁用, 请用指令 \x04!votes\x05 投票.", sName);
	return Plugin_Handled;
}

//这个命令是否已注册. votes_applemod 的命令都是用 RegConsoleCmd 注册的, 这里用来做能力探测,
//不再依赖"必须是某个特定版本"的库名.
bool HasVoteCommand(const char[] sCmd)
{
	if (sCmd[0] == '\0')
		return false;

	return GetCommandFlags(sCmd) != INVALID_FCVAR_FLAGS;
}

//投票后端在不在. 新版 votes_applemod 会 RegPluginLibrary("votes_applemod"), 旧版没有注册库名,
//所以命令存在也算就绪 —— 否则旧版后端会被误判成"不可用", 内置投票被全部拦掉.
bool IsVoteBackendLoaded()
{
	return LibraryExists("votes_applemod")
		|| HasVoteCommand("votesmap")
		|| HasVoteCommand("votesmapsmenu")
		|| HasVoteCommand("votesmaps2menu")
		|| HasVoteCommand("voteskick");
}

//转交前确认后端在, 不在就退回"已禁用"提示(并把原因写进日志, 只写一次).
bool RequireVoteBackend(int client)
{
	if (IsVoteBackendLoaded())
		return true;

	LogMissingBackendOnce();
	PrintTag(client, " 服务器投票插件当前不可用(votes_applemod 未加载), 游戏自带的投票\x04已禁用\x05, 请稍后再试或联系管理员.");
	return false;
}

//后端完全不在时记录一次日志. 管理员的排查顺序:
//1) sm plugins list 里有没有 votes_applemod.smx, 有没有报加载失败(native/扩展缺失);
//2) sm exts list 里 builtinvotes 是否 loaded;
//3) 加载顺序: votes_applemod 必须先于 l4d2_callvote.
void LogMissingBackendOnce()
{
	if (g_bLoggedMissingBackend)
		return;

	g_bLoggedMissingBackend = true;
	LogError("[l4d2_callvote] 找不到投票后端, 游戏自带投票会退回“已禁用”提示. "
		... "LibraryExists(\"votes_applemod\")=%d, votesmap=%d, votesmapsmenu=%d, votesmaps2menu=%d, voteskick=%d, builtinvotes(CreateBuiltinVote)=%d. "
		... "请确认 votes_applemod.smx 已加载(依赖 builtinvotes 扩展), 并且加载顺序在 l4d2_callvote 之前.",
		LibraryExists("votes_applemod") ? 1 : 0,
		HasVoteCommand("votesmap") ? 1 : 0,
		HasVoteCommand("votesmapsmenu") ? 1 : 0,
		HasVoteCommand("votesmaps2menu") ? 1 : 0,
		HasVoteCommand("voteskick") ? 1 : 0,
		(GetFeatureStatus(FeatureType_Native, "CreateBuiltinVote") == FeatureStatus_Available) ? 1 : 0);
}

//后端在但没有 votesmap(旧版 votes_applemod): 内置换图只能退回菜单, 记录一次原因.
void LogNoDirectMapVoteOnce()
{
	if (g_bLoggedNoVotesMap)
		return;

	g_bLoggedNoVotesMap = true;
	LogError("[l4d2_callvote] 已加载的 votes_applemod 没有 votesmap 命令(版本过旧), "
		... "内置“更换地图”投票只能退回地图菜单让玩家手选. 建议把 votes_applemod 更新到 v1.2.0+ "
		... "(带 votesmap / RegPluginLibrary)后重启服务器.");
}

//打开投票后端的地图菜单. 新旧版 votes_applemod 都只有 votesmapsmenu(官图) / votesmaps2menu(三方图),
//且这两个命令都不接受参数, 所以这里永远不带参数调用.
bool OpenMapVoteMenu(int client)
{
	if (HasVoteCommand("votesmapsmenu"))
	{
		ForwardVote(client, "votesmapsmenu");
		return true;
	}

	if (HasVoteCommand("votesmaps2menu"))
	{
		ForwardVote(client, "votesmaps2menu");
		return true;
	}

	return false;
}

//把命令转交给 votes_applemod. 转交期间置标志位, 防止转交出去的命令又绕回 callvote.
void ForwardVote(int client, const char[] fmt, any ...)
{
	char sCmd[192];
	VFormat(sCmd, sizeof(sCmd), fmt, 3);

	g_bForwarding[client] = true;
	FakeClientCommand(client, "%s", sCmd);	//用 "%s" 包一层: 命令里即使有 % 也不会被当格式串
	g_bForwarding[client] = false;
}

//清理内置投票带上来的参数: 去首尾空格, 遇到能注入控制台命令/破坏参数的字符就截断.
void CleanVoteArg(char[] sArg)
{
	TrimString(sArg);

	for (int i = 0; sArg[i] != '\0'; i++)
	{
		if (sArg[i] == ';' || sArg[i] == '"' || sArg[i] == '%' || sArg[i] == '\r' || sArg[i] == '\n')
		{
			sArg[i] = '\0';
			break;
		}
	}

	TrimString(sArg);
}

//是否全由数字组成(用于识别"纯数字章节号"这种没法安全换算的参数).
bool IsNumericString(const char[] sText)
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

//玩家有效性.
stock bool IsValidClient(int client)
{
	return client > 0 && client <= MaxClients && IsClientInGame(client);
}

//带统一前缀(\x04[提示]\x05)的聊天输出. SourcePawn 不支持相邻字符串字面量拼接,
//所以统一走这个封装, 不要在消息里重复写前缀.
void PrintTag(int client, const char[] fmt, any ...)
{
	char sMsg[256];
	VFormat(sMsg, sizeof(sMsg), fmt, 3);
	PrintToChat(client, "\x04[提示]\x05 %s", sMsg);
}
