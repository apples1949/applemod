/**
 * applemod_ladder_probe.sp —— 只读实体诊断探针（Stripper 交互梯子排障）
 *
 * 目的：不改任何实体、不改梯子/队伍/按钮状态，只把现场状态写进服务器
 * 控制台和 addons/sourcemod/logs/applemod_ladder_probe.log，便于判断：
 *   - 按 E / ForceSpawn 后哪些 am_* 实体真正创建了；
 *   - round_start / round_end 前后 func_simpleladder 有哪些、team 是多少；
 *   - 清理 Kill 到底删掉了哪些实体（OnEntityDestroyed 日志）；
 *   - 模板成员当前在世界上还有几个活实例；
 *   - 常驻按钮外观、控制体和自动逻辑实体的状态。
 *
 * 命令（服务器控制台或管理员聊天栏）：
 *   sm_ladprobe                 立即拍一张完整快照
 *   sm_ladprobe ladders         只看所有 func_simpleladder
 *   sm_ladprobe templates       只看所有 point_template 及其成员存活数
 *   sm_ladprobe buttons         只看 am_* 控制按钮 + am_* 动态模型
 *   sm_ladprobe autos           只看 logic_auto（含无 hammerid 的 Stripper 追加项）
 *   sm_ladprobe watch on|off    开关自动记录（默认开，也可用 ladprobe_auto）
 *   sm_ladprobe watch           查看自动记录开关
 *
 * 自动记录：
 *   - 开图 1s / 3s 快照；
 *   - round_end 当场快照及 +2s；
 *   - round_start 当场快照及 +0.5s / +1.5s；
 *   - 创建：所有 func_simpleladder、point_template；名字 am_* 的
 *     prop_dynamic / func_button；无 hammerid 的 logic_auto；
 *   - 销毁：上面这些被实际删除时记一条 [DESTROY ...]。
 *
 * 记录范围：只在以下 8 张有交互添加/修改的地图上工作，其它地图完全静默
 * （不创建/写入日志、不输出控制台、不挂自动定时器、不响应手动记录）：
 *   c1m2_streets、c2m2_fairgrounds、c2m3_coaster、c3m4_plantation、
 *   c5m3_cemetery、c5m4_quarter、c6m2_bedlam、c8m3_sewers。
 *
 * 纯观察接口（SourceMod 核心 + sdktools + sdkhooks），不依赖
 * Left4DHooks、multicolors 或旧的大插件，也没有 gamedata/内存补丁。
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>

#define PLUGIN_VERSION "1.0.0"
#define PROBE_MAX_EDICTS 2049
#define PROBE_LOG_FILE "applemod_ladder_probe.log"
#define PROBE_TEAM_UNKNOWN -999

ConVar g_cvarAuto;
bool g_bWatch = true;
bool g_bMapEnabled = false;
bool g_bTracked[PROBE_MAX_EDICTS];
StringMap g_smTrackedDesc;
char g_sLogPath[PLATFORM_MAX_PATH];
bool g_bLogReady = false;

enum ProbeSnap
{
	Snap_MapStart1 = 1,
	Snap_MapStart3,
	Snap_RoundStart05,
	Snap_RoundStart15,
	Snap_RoundEnd20
};

public Plugin myinfo =
{
	name        = "Applemod Ladder Probe",
	author      = "apples1949",
	description = "只读记录梯子/模板/按钮/自动逻辑实体的现场，用于排查交互梯子问题",
	version     = PLUGIN_VERSION,
	url         = ""
};

public void OnPluginStart()
{
	g_smTrackedDesc = new StringMap();
	g_cvarAuto = CreateConVar("ladprobe_auto", "1", "自动记录梯子探针日志：1=开 0=关", FCVAR_NONE, true, 0.0, true, 1.0);
	RegConsoleCmd("sm_ladprobe", Cmd_LadProbe, "只读梯子/模板/按钮诊断快照，详见 sm_ladprobe");
	RegConsoleCmd("sm_ladderprobe", Cmd_LadProbe, "同 sm_ladprobe");

	HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
	HookEvent("round_end", Event_RoundEnd, EventHookMode_PostNoCopy);

	g_bWatch = g_cvarAuto.BoolValue;
	ClearTracked();
}

/** 只有本模组实际添加/修改过交互内容（或需要排障）的 8 张图才记录。 */
bool IsSupportedProbeMap(const char[] map)
{
	return StrEqual(map, "c1m2_streets", false)
		|| StrEqual(map, "c2m2_fairgrounds", false)
		|| StrEqual(map, "c2m3_coaster", false)
		|| StrEqual(map, "c3m4_plantation", false)
		|| StrEqual(map, "c5m3_cemetery", false)
		|| StrEqual(map, "c5m4_quarter", false)
		|| StrEqual(map, "c6m2_bedlam", false)
		|| StrEqual(map, "c8m3_sewers", false);
}

/** 明确把日志定位到 SourceMod 根目录下的 logs 文件夹，并确保目录和文件可写。 */
void InitProbeLog()
{
	char logDir[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, logDir, sizeof(logDir), "logs");
	if (!DirExists(logDir))
		CreateDirectory(logDir, FPERM_O_READ|FPERM_O_EXEC|FPERM_G_READ|FPERM_G_EXEC|FPERM_U_READ|FPERM_U_WRITE|FPERM_U_EXEC);

	BuildPath(Path_SM, g_sLogPath, sizeof(g_sLogPath), "logs/" ... PROBE_LOG_FILE);
	File probeFile = OpenFile(g_sLogPath, "a");
	if (probeFile != null)
	{
		delete probeFile;
		g_bLogReady = true;
	}
	else
	{
		g_bLogReady = false;
		PrintToServer("[ladprobe] ERROR: cannot open log file for append: %s", g_sLogPath);
	}
}

public void OnConfigsExecuted()
{
	g_bWatch = g_cvarAuto.BoolValue;
}

public void OnMapStart()
{
	ClearTracked();
	g_bWatch = g_cvarAuto.BoolValue;

	char map[64], stamp[64];
	GetCurrentMap(map, sizeof(map));
	g_bMapEnabled = IsSupportedProbeMap(map);
	if (!g_bMapEnabled)
	{
		// 非 8 张目标图：不建日志文件、不打印、不挂延迟快照、不追踪实体创建/销毁。
		g_bLogReady = false;
		g_sLogPath[0] = '\0';
		return;
	}

	InitProbeLog();
	PrintToServer("[ladprobe] log file: %s (writable=%d)", g_sLogPath, g_bLogReady ? 1 : 0);

	FormatTime(stamp, sizeof(stamp), "%Y-%m-%d %H:%M:%S");
	ProbeOut(0, "");
	ProbeOut(0, "[LADPROBE] ================ MAP START map=%s wall=\"%s\" version=%s auto=%d log=\"%s\" ================", map, stamp, PLUGIN_VERSION, g_bWatch ? 1 : 0, g_sLogPath);

	if (g_bWatch)
	{
		CreateTimer(1.0, Timer_AutoSnapshot, view_as<any>(Snap_MapStart1), TIMER_FLAG_NO_MAPCHANGE);
		CreateTimer(3.0, Timer_AutoSnapshot, view_as<any>(Snap_MapStart3), TIMER_FLAG_NO_MAPCHANGE);
	}
}

public void OnMapEnd()
{
	if (g_bMapEnabled && g_bWatch)
		ProbeOut(0, "[LADPROBE] ================ MAP END t=%.3f ================", GetGameTime());
	ClearTracked();
	g_bMapEnabled = false;
}

public void OnPluginEnd()
{
	if (!g_bMapEnabled)
		return;
	// 插件被手动卸载时留下结束标记，避免日志看似突然中断。
	char map[64];
	GetCurrentMap(map, sizeof(map));
	ProbeOut(0, "[LADPROBE] ================ PLUGIN UNLOAD map=%s ================", map);
}

void ClearTracked()
{
	if (g_smTrackedDesc != null)
		g_smTrackedDesc.Clear();
	for (int i = 0; i < PROBE_MAX_EDICTS; i++)
		g_bTracked[i] = false;
}

bool HasAccess(int client)
{
	if (client == 0)
		return true;
	return CheckCommandAccess(client, "sm_ladprobe", ADMFLAG_GENERIC, true);
}

// ------------------------------------------------------------------ output

/** 输出到服务器控制台 + 日志文件；客户端发起时额外打印到该客户端控制台。 */
void ProbeOut(int client, const char[] fmt, any ...)
{
	if (!g_bMapEnabled)
		return;
	char buffer[1024];
	VFormat(buffer, sizeof(buffer), fmt, 3);
	PrintToServer("%s\n", buffer);
	if (g_bLogReady)
		LogToFileEx(g_sLogPath, "%s", buffer);
	if (client > 0 && client <= MaxClients && IsClientInGame(client))
		PrintToConsole(client, "%s\n", buffer);
}

void ReplyProbe(int client, const char[] fmt, any ...)
{
	char buffer[512];
	VFormat(buffer, sizeof(buffer), fmt, 3);
	if (client > 0 && client <= MaxClients && IsClientInGame(client))
		PrintToChat(client, "\x04[ladprobe]\x01 %s", buffer);
	else
		PrintToServer("[ladprobe] %s", buffer);
}

// ------------------------------------------------------------------ safe property reads

int GetIntSafe(int entity, PropType type, const char[] prop, int defValue)
{
	if (HasEntProp(entity, type, prop))
		return GetEntProp(entity, type, prop);
	return defValue;
}

float GetFloatSafe(int entity, PropType type, const char[] prop, float defValue)
{
	if (HasEntProp(entity, type, prop))
		return GetEntPropFloat(entity, type, prop);
	return defValue;
}

void GetVecSafe(int entity, PropType type, const char[] prop, float vec[3])
{
	vec[0] = vec[1] = vec[2] = 0.0;
	if (HasEntProp(entity, type, prop))
		GetEntPropVector(entity, type, prop, vec);
}

void GetStringSafe(int entity, PropType type, const char[] prop, char[] buf, int len)
{
	buf[0] = '\0';
	if (HasEntProp(entity, type, prop))
		GetEntPropString(entity, type, prop, buf, len);
}

void GetTeamLabel(int team, char[] out, int outLen)
{
	switch (team)
	{
		case 0: strcopy(out, outLen, "ANY");
		case 1: strcopy(out, outLen, "TEAM1");
		case 2: strcopy(out, outLen, "SURVIVOR");
		case 3: strcopy(out, outLen, "INFECTED");
		default: strcopy(out, outLen, "OTHER");
	}
}

bool IsAmName(const char[] name)
{
	return StrContains(name, "am_", false) == 0;
}

bool IsCloneName(const char[] name)
{
	return StrContains(name, "am_ladclimb_", false) == 0;
}

bool IsPropDynamicClass(const char[] cls)
{
	return StrEqual(cls, "prop_dynamic", false) || StrEqual(cls, "prop_dynamic_override", false);
}

void GetLadderTag(const char[] name, int hammerid, char[] tag, int tagLen)
{
	if (IsCloneName(name))
		strcopy(tag, tagLen, "AM_CLONE");
	else if (IsAmName(name))
		strcopy(tag, tagLen, "AM_OTHER");
	else if (hammerid > 0)
		strcopy(tag, tagLen, "NATIVE");
	else
		strcopy(tag, tagLen, "UNNAMED_OR_CFG_ADD");
}

void VecText(const float vec[3], char[] buf, int len, int decimals = 3)
{
	if (decimals == 2)
		FormatEx(buf, len, "%.2f %.2f %.2f", vec[0], vec[1], vec[2]);
	else
		FormatEx(buf, len, "%.3f %.3f %.3f", vec[0], vec[1], vec[2]);
}

// ------------------------------------------------------------------ formatters (one object = one line)

void FormatLadder(int entity, char[] out, int outLen)
{
	char name[160], tag[32], model[128];
	char sNormal[64], sOrigin[64], sAngles[64];
	char labelSend[16], labelData[16];
	float normal[3], origin[3], angles[3];
	int hammerid, teamSend, teamData;

	GetStringSafe(entity, Prop_Data, "m_iName", name, sizeof(name));
	GetStringSafe(entity, Prop_Data, "m_ModelName", model, sizeof(model));
	hammerid = GetIntSafe(entity, Prop_Data, "m_iHammerID", 0);
	GetLadderTag(name, hammerid, tag, sizeof(tag));

	teamSend = GetIntSafe(entity, Prop_Send, "m_iTeamNum", PROBE_TEAM_UNKNOWN);
	teamData = GetIntSafe(entity, Prop_Data, "m_iTeamNum", PROBE_TEAM_UNKNOWN);
	GetTeamLabel(teamSend, labelSend, sizeof(labelSend));
	GetTeamLabel(teamData, labelData, sizeof(labelData));
	GetVecSafe(entity, Prop_Send, "m_climbableNormal", normal);
	GetVecSafe(entity, Prop_Send, "m_vecOrigin", origin);
	GetVecSafe(entity, Prop_Send, "m_angRotation", angles);
	VecText(normal, sNormal, sizeof(sNormal), 3);
	VecText(origin, sOrigin, sizeof(sOrigin), 2);
	VecText(angles, sAngles, sizeof(sAngles), 2);

	FormatEx(out, outLen,
		"[LADDER] #%d name=\"%s\" tag=%s hammerid=%d model=\"%s\" modelidx=%d team_send=%d(%s) team_data=%d(%s) normal=(%s) origin=(%s) angles=(%s) solid=%d spawnflags=%d flags=%d eflags=%d moveType=%d",
		entity, name, tag, hammerid, model,
		GetIntSafe(entity, Prop_Data, "m_nModelIndex", -1),
		teamSend, labelSend, teamData, labelData,
		sNormal, sOrigin, sAngles,
		GetIntSafe(entity, Prop_Data, "m_nSolidType", -1),
		GetIntSafe(entity, Prop_Data, "m_spawnflags", -1),
		GetIntSafe(entity, Prop_Data, "m_fFlags", -1),
		GetIntSafe(entity, Prop_Data, "m_iEFlags", -1),
		GetIntSafe(entity, Prop_Data, "m_MoveType", -1));
}

void FormatProp(int entity, char[] out, int outLen)
{
	char cls[64], name[160], model[128], sOrigin[64], sAngles[64];
	char label[16];
	float origin[3], angles[3], normal[3];

	GetEdictClassname(entity, cls, sizeof(cls));
	GetStringSafe(entity, Prop_Data, "m_iName", name, sizeof(name));
	GetStringSafe(entity, Prop_Data, "m_ModelName", model, sizeof(model));
	GetVecSafe(entity, Prop_Data, "m_vecOrigin", origin);
	GetVecSafe(entity, Prop_Data, "m_angRotation", angles);
	GetVecSafe(entity, Prop_Send, "m_climbableNormal", normal);
	int teamSend = GetIntSafe(entity, Prop_Send, "m_iTeamNum", PROBE_TEAM_UNKNOWN);
	GetTeamLabel(teamSend, label, sizeof(label));
	VecText(origin, sOrigin, sizeof(sOrigin), 2);
	VecText(angles, sAngles, sizeof(sAngles), 2);

	FormatEx(out, outLen,
		"[PROP] #%d class=%s name=\"%s\" model=\"%s\" hammerid=%d modelidx=%d team_send=%d(%s) origin=(%s) angles=(%s) solid=%d spawnflags=%d flags=%d eflags=%d",
		entity, cls, name, model,
		GetIntSafe(entity, Prop_Data, "m_iHammerID", 0),
		GetIntSafe(entity, Prop_Data, "m_nModelIndex", -1),
		teamSend, label,
		sOrigin, sAngles,
		GetIntSafe(entity, Prop_Data, "m_nSolidType", -1),
		GetIntSafe(entity, Prop_Data, "m_spawnflags", -1),
		GetIntSafe(entity, Prop_Data, "m_fFlags", -1),
		GetIntSafe(entity, Prop_Data, "m_iEFlags", -1));
}

void FormatButton(int entity, char[] out, int outLen)
{
	char name[160], model[128], sOrigin[64], sAngles[64];
	char labelSend[16], labelData[16];
	float origin[3], angles[3];

	GetStringSafe(entity, Prop_Data, "m_iName", name, sizeof(name));
	GetStringSafe(entity, Prop_Data, "m_ModelName", model, sizeof(model));
	GetVecSafe(entity, Prop_Data, "m_vecOrigin", origin);
	GetVecSafe(entity, Prop_Data, "m_angRotation", angles);
	int teamSend = GetIntSafe(entity, Prop_Send, "m_iTeamNum", PROBE_TEAM_UNKNOWN);
	int teamData = GetIntSafe(entity, Prop_Data, "m_iTeamNum", PROBE_TEAM_UNKNOWN);
	GetTeamLabel(teamSend, labelSend, sizeof(labelSend));
	GetTeamLabel(teamData, labelData, sizeof(labelData));
	VecText(origin, sOrigin, sizeof(sOrigin), 2);
	VecText(angles, sAngles, sizeof(sAngles), 2);

	FormatEx(out, outLen,
		"[BUTTON] #%d name=\"%s\" hammerid=%d model=\"%s\" team_send=%d(%s) team_data=%d(%s) spawnflags=%d flags=%d eflags=%d solid=%d usable=%d toggle_state=%d stayPushed=%d locked=%d wait=%.3f origin=(%s) angles=(%s)",
		entity, name,
		GetIntSafe(entity, Prop_Data, "m_iHammerID", 0), model,
		teamSend, labelSend, teamData, labelData,
		GetIntSafe(entity, Prop_Data, "m_spawnflags", -1),
		GetIntSafe(entity, Prop_Data, "m_fFlags", -1),
		GetIntSafe(entity, Prop_Data, "m_iEFlags", -1),
		GetIntSafe(entity, Prop_Data, "m_nSolidType", -1),
		GetIntSafe(entity, Prop_Send, "m_usable", -1),
		GetIntSafe(entity, Prop_Data, "m_toggle_state", -1),
		GetIntSafe(entity, Prop_Data, "m_fStayPushed", -1),
		GetIntSafe(entity, Prop_Data, "m_bLocked", -1),
		GetFloatSafe(entity, Prop_Data, "m_flWait", -999.0),
		sOrigin, sAngles);
}

void FormatAuto(int entity, char[] out, int outLen)
{
	char name[160], sOrigin[64];
	float origin[3];

	GetStringSafe(entity, Prop_Data, "m_iName", name, sizeof(name));
	GetVecSafe(entity, Prop_Data, "m_vecOrigin", origin);
	VecText(origin, sOrigin, sizeof(sOrigin), 2);
	FormatEx(out, outLen, "[AUTO] #%d name=\"%s\" hammerid=%d origin=(%s)", entity, name, GetIntSafe(entity, Prop_Data, "m_iHammerID", 0), sOrigin);
}

/** 模板摘要（含成员名字列表），用于创建/销毁追踪。成员存活数在完整快照里单独打印。 */
void FormatTemplateSummary(int entity, char[] out, int outLen)
{
	char name[160], members[640], key[16], val[128];
	int used = 0;

	GetStringSafe(entity, Prop_Data, "m_iName", name, sizeof(name));
	members[0] = '\0';
	for (int n = 1; n <= 16; n++)
	{
		FormatEx(key, sizeof(key), "Template%02d", n);
		GetStringSafe(entity, Prop_Data, key, val, sizeof(val));
		if (val[0] == '\0')
			continue;
		if (used > 0)
			used += FormatEx(members[used], sizeof(members) - used, "%s", ",");
		used += FormatEx(members[used], sizeof(members) - used, "%s", val);
	}

	FormatEx(out, outLen, "[TEMPLATE] #%d name=\"%s\" hammerid=%d spawnflags=%d members=\"%s\"", entity, name, GetIntSafe(entity, Prop_Data, "m_iHammerID", 0), GetIntSafe(entity, Prop_Data, "m_spawnflags", 0), members);
}

// ------------------------------------------------------------------ live snapshots

void CountLiveByName(const char[] wanted, int &exact, int &ampSuffix)
{
	exact = 0;
	ampSuffix = 0;
	int wantedLen = strlen(wanted);
	if (wantedLen == 0)
		return;

	char name[256];
	for (int ent = 1; ent < GetMaxEntities(); ent++)
	{
		if (!IsValidEntity(ent))
			continue;
		GetStringSafe(ent, Prop_Data, "m_iName", name, sizeof(name));
		if (name[0] == '\0')
			continue;
		if (StrEqual(name, wanted, false))
		{
			exact++;
		}
		else if (strncmp(name, wanted, wantedLen) == 0 && name[wantedLen] == '&')
		{
			// 模板不给 spawnflags=2 时引擎可能加 &0001 后缀；一并统计。
			ampSuffix++;
		}
	}
}

void DumpLadders(int client)
{
	char cls[64], line[1024], name[160], tag[32];
	int total = 0, cAny = 0, cSurv = 0, cInf = 0, cOther = 0, cMismatch = 0;
	int clones = 0, amOther = 0, nativeCount = 0, unnamed = 0;
	float gt = GetGameTime();

	for (int ent = 1; ent < GetMaxEntities(); ent++)
	{
		if (!IsValidEntity(ent))
			continue;
		if (!GetEdictClassname(ent, cls, sizeof(cls)) || !StrEqual(cls, "func_simpleladder", false))
			continue;

		FormatLadder(ent, line, sizeof(line));
		ProbeOut(client, "%s", line);
		total++;

		GetStringSafe(ent, Prop_Data, "m_iName", name, sizeof(name));
		int hid = GetIntSafe(ent, Prop_Data, "m_iHammerID", 0);
		GetLadderTag(name, hid, tag, sizeof(tag));
		if (IsCloneName(name))
			clones++;
		else if (IsAmName(name))
			amOther++;
		else if (hid > 0)
			nativeCount++;
		else
			unnamed++;

		int teamSend = GetIntSafe(ent, Prop_Send, "m_iTeamNum", PROBE_TEAM_UNKNOWN);
		int teamData = GetIntSafe(ent, Prop_Data, "m_iTeamNum", PROBE_TEAM_UNKNOWN);
		if (teamSend != teamData)
			cMismatch++;
		switch (teamSend)
		{
			case 0: cAny++;
			case 2: cSurv++;
			case 3: cInf++;
			default: cOther++;
		}
	}

	ProbeOut(client, "[LADDER_SUMMARY] t=%.3f total=%d team_send_any0=%d team_send_survivor2=%d team_send_infected3=%d other=%d team_send_data_mismatch=%d am_clones_live=%d am_other_named=%d native_hammerid=%d unnamed_or_cfg_add=%d",
		gt, total, cAny, cSurv, cInf, cOther, cMismatch, clones, amOther, nativeCount, unnamed);
}

void DumpTemplates(int client)
{
	char cls[64], line[1024], name[160], key[16], member[160], sOrigin[64], sAngles[64];
	float origin[3], angles[3];
	int total = 0, amTemplates = 0, memberLines = 0, exact, ampSuffix;

	for (int ent = 1; ent < GetMaxEntities(); ent++)
	{
		if (!IsValidEntity(ent))
			continue;
		if (!GetEdictClassname(ent, cls, sizeof(cls)) || !StrEqual(cls, "point_template", false))
			continue;

		total++;
		GetStringSafe(ent, Prop_Data, "m_iName", name, sizeof(name));
		if (StrContains(name, "am_tpl_", false) == 0)
			amTemplates++;
		FormatTemplateSummary(ent, line, sizeof(line));
		GetVecSafe(ent, Prop_Data, "m_vecOrigin", origin);
		GetVecSafe(ent, Prop_Data, "m_angRotation", angles);
		VecText(origin, sOrigin, sizeof(sOrigin), 2);
		VecText(angles, sAngles, sizeof(sAngles), 2);
		ProbeOut(client, "%s origin=(%s) angles=(%s)", line, sOrigin, sAngles);

		for (int n = 1; n <= 16; n++)
		{
			FormatEx(key, sizeof(key), "Template%02d", n);
			GetStringSafe(ent, Prop_Data, key, member, sizeof(member));
			if (member[0] == '\0')
				continue;
			CountLiveByName(member, exact, ampSuffix);
			memberLines++;
			ProbeOut(client, "[TEMPLATE_MEMBER] tpl=\"%s\" field=%s member=\"%s\" live_exact=%d live_amp_suffix=%d", name, key, member, exact, ampSuffix);
		}
	}
	ProbeOut(client, "[TEMPLATE_SUMMARY] t=%.3f point_templates_total=%d am_point_templates=%d member_fields=%d", GetGameTime(), total, amTemplates, memberLines);
}

void DumpProps(int client)
{
	char cls[64], line[1024], name[160];
	int total = 0, visuals = 0, buttons = 0, other = 0;

	for (int ent = 1; ent < GetMaxEntities(); ent++)
	{
		if (!IsValidEntity(ent))
			continue;
		if (!GetEdictClassname(ent, cls, sizeof(cls)) || !IsPropDynamicClass(cls))
			continue;
		GetStringSafe(ent, Prop_Data, "m_iName", name, sizeof(name));
		if (!IsAmName(name))
			continue;

		FormatProp(ent, line, sizeof(line));
		ProbeOut(client, "%s", line);
		total++;
		if (StrContains(name, "am_ladvis_", false) == 0)
			visuals++;
		else if (StrContains(name, "am_btn_", false) == 0)
			buttons++;
		else
			other++;
	}
	ProbeOut(client, "[PROP_SUMMARY] t=%.3f am_props_live=%d am_ladvis=%d am_btn_visual=%d other=%d", GetGameTime(), total, visuals, buttons, other);
}

void DumpButtons(int client)
{
	char cls[64], line[1024], name[160];
	int total = 0, usableCount = 0, pressedCount = 0;

	for (int ent = 1; ent < GetMaxEntities(); ent++)
	{
		if (!IsValidEntity(ent))
			continue;
		if (!GetEdictClassname(ent, cls, sizeof(cls)) || !StrEqual(cls, "func_button", false))
			continue;
		GetStringSafe(ent, Prop_Data, "m_iName", name, sizeof(name));
		if (!IsAmName(name))
			continue;

		FormatButton(ent, line, sizeof(line));
		ProbeOut(client, "%s", line);
		total++;
		if (GetIntSafe(ent, Prop_Send, "m_usable", -1) == 1)
			usableCount++;
		if (GetIntSafe(ent, Prop_Data, "m_toggle_state", -1) == 1)
			pressedCount++;
	}
	ProbeOut(client, "[BUTTON_SUMMARY] t=%.3f am_func_buttons=%d m_usable_1=%d toggle_state_1=%d", GetGameTime(), total, usableCount, pressedCount);
}

void DumpAutos(int client)
{
	char cls[64], line[1024], name[160];
	int total = 0, withHammer = 0, withoutHammer = 0;

	for (int ent = 1; ent < GetMaxEntities(); ent++)
	{
		if (!IsValidEntity(ent))
			continue;
		if (!GetEdictClassname(ent, cls, sizeof(cls)) || !StrEqual(cls, "logic_auto", false))
			continue;

		GetStringSafe(ent, Prop_Data, "m_iName", name, sizeof(name));
		FormatAuto(ent, line, sizeof(line));
		ProbeOut(client, "%s", line);
		total++;
		if (GetIntSafe(ent, Prop_Data, "m_iHammerID", 0) > 0)
			withHammer++;
		else
			withoutHammer++;
	}
	ProbeOut(client, "[AUTO_SUMMARY] t=%.3f logic_auto_total=%d with_hammerid=%d without_hammerid=%d", GetGameTime(), total, withHammer, withoutHammer);
}

void DumpSnapshot(const char[] reason, int client)
{
	char map[64], stamp[64];
	GetCurrentMap(map, sizeof(map));
	FormatTime(stamp, sizeof(stamp), "%Y-%m-%d %H:%M:%S");
	ProbeOut(client, "");
	ProbeOut(client, "[LADPROBE] ==================== SNAPSHOT reason=%s map=%s gameTime=%.3f wall=\"%s\" ====================", reason, map, GetGameTime(), stamp);
	DumpLadders(client);
	DumpTemplates(client);
	DumpProps(client);
	DumpButtons(client);
	DumpAutos(client);
	ProbeOut(client, "[LADPROBE] ==================== SNAPSHOT END reason=%s ====================", reason);
}

// ------------------------------------------------------------------ automatic timeline

Action Timer_AutoSnapshot(Handle timer, any data)
{
	if (!g_bMapEnabled || !g_bWatch)
		return Plugin_Stop;
	switch (view_as<ProbeSnap>(data))
	{
		case Snap_MapStart1: DumpSnapshot("map_start+1.0s", 0);
		case Snap_MapStart3: DumpSnapshot("map_start+3.0s", 0);
		case Snap_RoundStart05: DumpSnapshot("round_start+0.5s", 0);
		case Snap_RoundStart15: DumpSnapshot("round_start+1.5s", 0);
		case Snap_RoundEnd20: DumpSnapshot("round_end+2.0s", 0);
	}
	return Plugin_Stop;
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	if (!g_bMapEnabled || !g_bWatch)
		return;
	// round_start 在 CleanUpMap 重载实体之后、logic_auto 的 +0.2s Think 之前触发。
	DumpSnapshot("round_start(immediate)", 0);
	CreateTimer(0.5, Timer_AutoSnapshot, view_as<any>(Snap_RoundStart05), TIMER_FLAG_NO_MAPCHANGE);
	CreateTimer(1.5, Timer_AutoSnapshot, view_as<any>(Snap_RoundStart15), TIMER_FLAG_NO_MAPCHANGE);
}

public void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
	if (!g_bMapEnabled || !g_bWatch)
		return;
	DumpSnapshot("round_end(immediate)", 0);
	CreateTimer(2.0, Timer_AutoSnapshot, view_as<any>(Snap_RoundEnd20), TIMER_FLAG_NO_MAPCHANGE);
}

// ------------------------------------------------------------------ entity creation / destruction tracking

public void OnEntityCreated(int entity, const char[] classname)
{
	if (!g_bMapEnabled || !g_bWatch || entity <= 0 || entity >= PROBE_MAX_EDICTS)
		return;

	g_bTracked[entity] = false;
	char key[16];
	IntToString(entity, key, sizeof(key));
	g_smTrackedDesc.Remove(key);

	// OnEntityCreated 在 keyvalue 解析和 Spawn 之前触发，延后 0.05 秒读成品状态。
	if (StrEqual(classname, "func_simpleladder", false)
		|| StrEqual(classname, "point_template", false)
		|| StrEqual(classname, "func_button", false)
		|| IsPropDynamicClass(classname)
		|| StrEqual(classname, "logic_auto", false))
	{
		CreateTimer(0.05, Timer_InspectNewEntity, EntIndexToEntRef(entity), TIMER_FLAG_NO_MAPCHANGE);
	}
}

public void OnEntityDestroyed(int entity)
{
	if (!g_bMapEnabled || !g_bWatch || entity <= 0 || entity >= PROBE_MAX_EDICTS)
		return;
	if (!g_bTracked[entity])
		return;

	char key[16], desc[1024];
	IntToString(entity, key, sizeof(key));
	if (g_smTrackedDesc.GetString(key, desc, sizeof(desc)))
		ProbeOut(0, "[DESTROY t=%.3f] %s", GetGameTime(), desc);
	g_smTrackedDesc.Remove(key);
	g_bTracked[entity] = false;
}

Action Timer_InspectNewEntity(Handle timer, any ref)
{
	if (!g_bMapEnabled || !g_bWatch)
		return Plugin_Stop;

	int ent = EntRefToEntIndex(ref);
	if (ent == INVALID_ENT_REFERENCE || ent <= 0 || ent >= PROBE_MAX_EDICTS || !IsValidEntity(ent))
		return Plugin_Stop;

	char cls[64], name[160], line[1024];
	int hammerid;
	if (!GetEdictClassname(ent, cls, sizeof(cls)))
		return Plugin_Stop;
	GetStringSafe(ent, Prop_Data, "m_iName", name, sizeof(name));
	hammerid = GetIntSafe(ent, Prop_Data, "m_iHammerID", 0);

	bool track = false;
	if (StrEqual(cls, "func_simpleladder", false))
	{
		FormatLadder(ent, line, sizeof(line));
		track = true;
	}
	else if (StrEqual(cls, "point_template", false))
	{
		FormatTemplateSummary(ent, line, sizeof(line));
		track = true;
	}
	else if (IsPropDynamicClass(cls) && IsAmName(name))
	{
		FormatProp(ent, line, sizeof(line));
		track = true;
	}
	else if (StrEqual(cls, "func_button", false) && IsAmName(name))
	{
		FormatButton(ent, line, sizeof(line));
		track = true;
	}
	else if (StrEqual(cls, "logic_auto", false) && hammerid == 0)
	{
		// 地图原生 logic_auto 带 hammerid；只追踪无 hammerid 的追加项（含本模组）。
		FormatAuto(ent, line, sizeof(line));
		track = true;
	}

	if (!track)
		return Plugin_Stop;

	char key[16];
	IntToString(ent, key, sizeof(key));
	g_smTrackedDesc.SetString(key, line);
	g_bTracked[ent] = true;
	ProbeOut(0, "[CREATED t=%.3f] %s", GetGameTime(), line);
	return Plugin_Stop;
}

// ------------------------------------------------------------------ commands

public Action Cmd_LadProbe(int client, int args)
{
	if (!HasAccess(client))
	{
		ReplyProbe(client, "需要管理员权限（ADMFLAG_GENERIC）。");
		return Plugin_Handled;
	}

	if (!g_bMapEnabled)
	{
		char currentMap[64];
		GetCurrentMap(currentMap, sizeof(currentMap));
		ReplyProbe(client, "当前地图 %s 不在记录白名单内，仅记录 c1m2/c2m2/c2m3/c3m4/c5m3/c5m4/c6m2/c8m3 这 8 张图。", currentMap);
		return Plugin_Handled;
	}

	char sub[32];
	if (args < 1)
		strcopy(sub, sizeof(sub), "now");
	else
		GetCmdArg(1, sub, sizeof(sub));

	if (StrEqual(sub, "watch", false) || StrEqual(sub, "auto", false))
	{
		bool newVal;
		if (args < 2)
		{
			newVal = !g_bWatch;
		}
		else
		{
			char value[16];
			GetCmdArg(2, value, sizeof(value));
			newVal = StrEqual(value, "on", false) || StrEqual(value, "1", false) || StrEqual(value, "true", false);
		}
		g_bWatch = newVal;
		g_cvarAuto.SetInt(g_bWatch ? 1 : 0);
		ReplyProbe(client, "自动记录已%s（ladprobe_auto=%d）。", g_bWatch ? "开启" : "关闭", g_bWatch ? 1 : 0);
		return Plugin_Handled;
	}

	if (StrEqual(sub, "now", false) || StrEqual(sub, "all", false) || StrEqual(sub, "snapshot", false))
	{
		DumpSnapshot("manual", client);
		ReplyProbe(client, "完整快照已输出到服务器控制台、你的客户端控制台和日志文件 %s（可写=%d）。", g_sLogPath, g_bLogReady ? 1 : 0);
		return Plugin_Handled;
	}

	if (StrEqual(sub, "ladders", false) || StrEqual(sub, "ladder", false))
	{
		DumpLadders(client);
		ReplyProbe(client, "梯子清单已输出，详见日志文件 %s（可写=%d）。", g_sLogPath, g_bLogReady ? 1 : 0);
		return Plugin_Handled;
	}

	if (StrEqual(sub, "templates", false) || StrEqual(sub, "template", false) || StrEqual(sub, "tpl", false))
	{
		DumpTemplates(client);
		ReplyProbe(client, "模板清单已输出，详见日志文件 %s（可写=%d）。", g_sLogPath, g_bLogReady ? 1 : 0);
		return Plugin_Handled;
	}

	if (StrEqual(sub, "buttons", false) || StrEqual(sub, "button", false) || StrEqual(sub, "props", false))
	{
		DumpProps(client);
		DumpButtons(client);
		ReplyProbe(client, "am_* 动态模型与按钮清单已输出，详见日志文件 %s（可写=%d）。", g_sLogPath, g_bLogReady ? 1 : 0);
		return Plugin_Handled;
	}

	if (StrEqual(sub, "autos", false) || StrEqual(sub, "auto_logic", false) || StrEqual(sub, "logic_auto", false))
	{
		DumpAutos(client);
		ReplyProbe(client, "logic_auto 清单已输出，详见日志文件 %s（可写=%d）。", g_sLogPath, g_bLogReady ? 1 : 0);
		return Plugin_Handled;
	}

	ReplyProbe(client, "用法：sm_ladprobe [now|ladders|templates|buttons|autos|watch on|off]");
	return Plugin_Handled;
}
