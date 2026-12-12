public Plugin myinfo =
{
	name = "Kick Loading",
	author = "Bacardi",
	description = "Kick connecting players if takes too long",
	version = "18.8.2022",
	url = "http://www.sourcemod.net/"
};


ConVar kickloadstuckers_duration;
ConVar kickloadstuckers_exempt_steamids;
Handle playertimers[MAXPLAYERS+1];

// 豁免：只有认证后的 SteamID64 匹配 kickloadstuckers_exempt_steamids 的玩家
// 才不会因连接超时被自动踢出。显示名称可被任意玩家伪造，因此不再按名称豁免。
bool IsExemptSteamId(int client)
{
	char sList[1024];
	kickloadstuckers_exempt_steamids.GetString(sList, sizeof(sList));
	TrimString(sList);

	if (sList[0] == '\0')
		return false;

	char sSteamId[32];
	if (!GetClientAuthId(client, AuthId_SteamID64, sSteamId, sizeof(sSteamId), true))
		return false;

	char sEntries[64][32];
	int iCount = ExplodeString(sList, ",", sEntries, sizeof(sEntries), sizeof(sEntries[]));

	for (int i = 0; i < iCount; i++)
	{
		TrimString(sEntries[i]);
		if (sEntries[i][0] != '\0' && StrEqual(sEntries[i], sSteamId, false))
			return true;
	}

	return false;
}

public void OnPluginStart()
{
	LoadTranslations("common.phrases");

	RegAdminCmd("sm_kickloading", kickloading, ADMFLAG_KICK, "Kick all players who are connecting into server but are not yet in game.");
	kickloadstuckers_duration = CreateConVar("kickloadstuckers_duration", "60.0", "Kick player after this many second if they still connecting to server", _, true, 60.0);
	kickloadstuckers_exempt_steamids = CreateConVar("kickloadstuckers_exempt_steamids", "", "Comma-separated SteamID64s that never get kicked for loading too long (empty = no exemption)", FCVAR_NONE);
}


public Action kickloading(int client, int args)
{
	bool kicked = false;

	for(int i = 1; i <= MaxClients; i++)
	{
		// Let's skip those who have not timer running
		if(playertimers[i] == null)
			continue;

		// To be safe side, skip these
		if(i == client || !IsClientConnected(i) || IsFakeClient(i))
			continue;

		if(!IsClientInGame(i) && !IsClientInKickQueue(i))
		{
			kicked = true;
			//ShowActivity2(client, "[SM]", "踢出连接中的玩家 %N", i);
			LogAction(client, i, "管理员 \"%L\" 踢出加载中的玩家 \"%L\"", client, i);
			KickClient(i, "Admin kicked connecting players", i);
			
			// Timer should end when player disconnect
		}
	}

	if(!kicked)
		ReplyToTargetError(client, COMMAND_TARGET_NONE);


	return Plugin_Handled;
}

public void OnClientDisconnect(int client)
{
	if(playertimers[client] != null)
		delete playertimers[client];
}

public void OnClientPutInServer(int client)
{
	if(playertimers[client] != null)
		delete playertimers[client];
}

public void OnClientConnected(int client)
{

	if(playertimers[client] != null)
		delete playertimers[client];

	if(IsFakeClient(client))
		return;


	char steamid[30];

	if(GetClientAuthId(client, AuthId_Engine, steamid, sizeof(steamid)))
	{
		// Find player steamid from admin cache (this is not good method for admin immunity check, but we handle client upon connection...)
		if(FindAdminByIdentity(AUTHMETHOD_STEAM, steamid) != INVALID_ADMIN_ID)
			return;
	}

	// 豁免：只按认证后的 SteamID64 匹配配置名单（显示名称可伪造，绝不参与豁免判断）
	if(IsExemptSteamId(client))
		return;


	DataPack pack;
	playertimers[client] = CreateDataTimer(kickloadstuckers_duration.FloatValue, TimerKick, pack);

	pack.WriteCell(client);
	pack.WriteCell(GetClientUserId(client));
	pack.Reset();

	//PrintToServer(" - TimerKick created %N", client);
}


public void OnClientAuthorized(int client, const char[] auth)
{
	// OnClientConnected 时 SteamID64 可能还没认证完成；授权通过后再查一次名单，
	// 命中就取消已创建的连接超时计时器（名单只认认证后的 SteamID64）。
	if(playertimers[client] != null && IsExemptSteamId(client))
	{
		delete playertimers[client];
		playertimers[client] = null;
	}
}

public Action TimerKick(Handle timer, DataPack pack)
{
	int index = pack.ReadCell();

	// clear handle first
	playertimers[index] = null;

	int client = GetClientOfUserId(pack.ReadCell());

	// when we not find client index anymore with given userid
	if(client == 0)
		return Plugin_Continue;


	// Player still not in game, player is not in kick queue
	if(!IsClientInGame(client) && !IsClientInKickQueue(client))
	{
		LogAction(0, client, "玩家 %N 因连接时长大于 %0.0f 秒而自动踢出!", client, kickloadstuckers_duration.FloatValue);
		//ShowActivity(0, "玩家 %N 因连接时长大于 %0.0f 秒而自动踢出!", client, kickloadstuckers_duration.FloatValue);
		KickClient(client, "你因连接时长大于 %0.0f 秒而自动踢出!", kickloadstuckers_duration.FloatValue);
	}


	return Plugin_Continue;
}
