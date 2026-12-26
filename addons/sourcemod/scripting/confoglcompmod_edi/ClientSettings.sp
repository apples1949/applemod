#if defined __client_settings_include
	#endinput
#endif
#define __client_settings_include

#define CLS_MODULE_NAME				"ClientSettings"

#define CLS_CVAR_MAXLEN				64
#define CLIENT_CHECK_INTERVAL		5.0

enum /*CLSAction*/
{
	CLSA_Kick = 0,
	CLSA_Log
};

enum struct CLSEntry
{
	bool CLSE_hasMin;
	float CLSE_min;
	bool CLSE_hasMax;
	float CLSE_max;
	int CLSE_action;
	char CLSE_cvar[CLS_CVAR_MAXLEN];
}

static ArrayList
	ClientSettingsArray = null;

static Handle
	ClientSettingsCheckTimer = null;

void CLS_OnModuleStart()
{
	CLSEntry clsetting;

	ClientSettingsArray = new ArrayList(sizeof(clsetting));

	RegConsoleCmd("confogl_clientsettings", _ClientSettings_Cmd, "列出由 Confogl 强制检查的客户端设置");

	/* Using Server Cmd instead of admin because these shouldn't really be changed on the fly */
	RegServerCmd("confogl_trackclientcvar", _TrackClientCvar_Cmd, "添加由 Confogl 跟踪并强制检查的客户端参数");
	RegServerCmd("confogl_resetclientcvars", _ResetTracking_Cmd, "移除所有已跟踪的客户端参数（比赛模式进行中不可调用）");
	RegServerCmd("confogl_startclientchecking", _StartClientChecking_Cmd, "开始检查并强制校验本插件跟踪的客户端参数");
}

static void ClearAllSettings()
{
	ClientSettingsArray.Clear();
}

static Action _CheckClientSettings_Timer(Handle hTimer)
{
	if (!IsPluginEnabled()) {
		if (IsDebugEnabled()) {
			LogMessage("[%s] Stopping client settings tracking", CLS_MODULE_NAME);
		}

		ClientSettingsCheckTimer = null;
		return Plugin_Stop;
	}

	EnforceAllCliSettings();
	return Plugin_Continue;
}

static void EnforceAllCliSettings()
{
	for (int i = 1; i <= MaxClients; i++) {
		if (IsClientInGame(i) && !IsFakeClient(i)) {
			EnforceCliSettings(i);
		}
	}
}

static void EnforceCliSettings(int client)
{
	int iSize = ClientSettingsArray.Length;
	CLSEntry clsetting;
	for (int i = 0; i < iSize; i++) {
		ClientSettingsArray.GetArray(i, clsetting, sizeof(clsetting));

		QueryClientConVar(client, clsetting.CLSE_cvar, _EnforceCliSettings_QueryReply, i);
	}
}

static void _EnforceCliSettings_QueryReply(QueryCookie cookie, int client, ConVarQueryResult result, \
												const char[] cvarName, const char[] cvarValue, any value)
{
	if (!IsClientConnected(client) || !IsClientInGame(client) || IsClientInKickQueue(client)) {
		// Client disconnected or got kicked already
		return;
	}

	if (result) {
		LogMessage("[%s] Couldn't retrieve cvar %s from %L, kicked from server", CLS_MODULE_NAME, cvarName, client);
		KickClient(client, "无法读取服务器要求的cvar '%s'（受保护或缺失）！", cvarName);
		return;
	}

	float fCvarVal = StringToFloat(cvarValue);
	int clsetting_index = value;

	CLSEntry clsetting;
	ClientSettingsArray.GetArray(clsetting_index, clsetting, sizeof(clsetting));

	if ((clsetting.CLSE_hasMin && fCvarVal < clsetting.CLSE_min)
		|| (clsetting.CLSE_hasMax && fCvarVal > clsetting.CLSE_max)
	) {
		switch (clsetting.CLSE_action) {
			case CLSA_Kick: {
				LogMessage("[%s] Kicking %L for bad %s value (%f). Min: %d %f Max: %d %f", \
									CLS_MODULE_NAME, client, cvarName, fCvarVal, clsetting.CLSE_hasMin, \
										clsetting.CLSE_min, clsetting.CLSE_hasMax, clsetting.CLSE_max);

				CPrintToChatAll("{blue}[{default}Confogl{blue}] {olive}%L{default} 因修改了服务器不允许的cvar  '{green}%s{default}'{blue}({default}%f{blue})，已被踢出服务器", \
									client, cvarName, fCvarVal);

				char kickMessage[256] = "你修改了服务器不允许的cvar：";
				Format(kickMessage, sizeof(kickMessage), "%s%s (%f)", kickMessage, cvarName, fCvarVal);

				if (clsetting.CLSE_hasMin) {
					Format(kickMessage, sizeof(kickMessage), "%s，最小值 %.2f", kickMessage, clsetting.CLSE_min);
				}

				if (clsetting.CLSE_hasMax) {
					Format(kickMessage, sizeof(kickMessage), "%s，最大值 %.2f", kickMessage, clsetting.CLSE_max);
				}

				KickClient(client, "%s", kickMessage);
			}
			case CLSA_Log: {
				LogMessage("[%s] Client %L has a bad %s value (%f). Min: %d %f Max: %d %f", \
									CLS_MODULE_NAME, client, cvarName, fCvarVal, clsetting.CLSE_hasMin, \
										clsetting.CLSE_min, clsetting.CLSE_hasMax, clsetting.CLSE_max);
			}
		}
	}
}

static Action _ClientSettings_Cmd(int client, int args)
{
	int iSize = ClientSettingsArray.Length;
	ReplyToCommand(client, "[Confogl] 已跟踪的客户端参数（共 %d 个）", iSize);

	CLSEntry clsetting;

	char message[256], shortbuf[64];
	for (int i = 0; i < iSize; i++) {
		ClientSettingsArray.GetArray(i, clsetting, sizeof(clsetting));
		FormatEx(message, sizeof(message), "[Confogl] 客户端参数：%s ", clsetting.CLSE_cvar);

		if (clsetting.CLSE_hasMin) {
			FormatEx(shortbuf, sizeof(shortbuf), "最小值：%f ", clsetting.CLSE_min);
			StrCat(message, sizeof(message), shortbuf);
		}

		if (clsetting.CLSE_hasMax) {
			FormatEx(shortbuf, sizeof(shortbuf), "最大值：%f ", clsetting.CLSE_max);
			StrCat(message, sizeof(message), shortbuf);
		}

		switch (clsetting.CLSE_action) {
			case CLSA_Kick: {
				StrCat(message, sizeof(message), "处理方式：踢出");
			}
			case CLSA_Log: {
				StrCat(message, sizeof(message), "处理方式：仅记录日志");
			}
		}

		ReplyToCommand(client, message);
	}

	return Plugin_Handled;
}

static Action _TrackClientCvar_Cmd(int args)
{
	if (args < 3 || args == 4) {
		PrintToServer("用法：confogl_trackclientcvar <cvar> <hasMin> <min> [<hasMax> <max> [<action>]]");

		if (IsDebugEnabled()) {
			char cmdbuf[128];
			GetCmdArgString(cmdbuf, sizeof(cmdbuf));
			Debug_LogError(CLS_MODULE_NAME, "Invalid track client cvar: %s", cmdbuf);
		}

		return Plugin_Handled;
	}

	char sBuffer[CLS_CVAR_MAXLEN], cvar[CLS_CVAR_MAXLEN];
	bool hasMax;
	float max;
	int action = CLSA_Kick;

	GetCmdArg(1, cvar, sizeof(cvar));

	if (!strlen(cvar)) {
		PrintToServer("无法读取参数名");

		if (IsDebugEnabled()) {
			char cmdbuf[128];
			GetCmdArgString(cmdbuf, sizeof(cmdbuf));
			Debug_LogError(CLS_MODULE_NAME, "Invalid track client cvar: %s", cmdbuf);
		}

		return Plugin_Handled;
	}

	GetCmdArg(2, sBuffer, sizeof(sBuffer));
	bool hasMin = view_as<bool>(StringToInt(sBuffer));

	GetCmdArg(3, sBuffer, sizeof(sBuffer));
	float min = StringToFloat(sBuffer);

	if (args >= 5) {
		GetCmdArg(4, sBuffer, sizeof(sBuffer));
		hasMax = view_as<bool>(StringToInt(sBuffer));

		GetCmdArg(5, sBuffer, sizeof(sBuffer));
		max = StringToFloat(sBuffer);
	}

	if (args >= 6) {
		GetCmdArg(6, sBuffer, sizeof(sBuffer));
		action = StringToInt(sBuffer);
	}

	_AddClientCvar(cvar, hasMin, min, hasMax, max, action);

	return Plugin_Handled;
}

static Action _ResetTracking_Cmd(int args)
{
	if (ClientSettingsCheckTimer != null) {
		PrintToServer("比赛进行中无法重置跟踪设置");
		return Plugin_Handled;
	}

	ClearAllSettings();
	PrintToServer("客户端参数跟踪信息已重置！");

	return Plugin_Handled;
}

static Action _StartClientChecking_Cmd(int args)
{
	_StartTracking();

	return Plugin_Handled;
}

static void _StartTracking()
{
	if (IsPluginEnabled() && ClientSettingsCheckTimer == null) {
		if (IsDebugEnabled()) {
			LogMessage("[%s] Starting repeating check timer", CLS_MODULE_NAME);
		}

		ClientSettingsCheckTimer = CreateTimer(CLIENT_CHECK_INTERVAL, _CheckClientSettings_Timer, _, TIMER_REPEAT);
	} else {
		PrintToServer("无法启动参数跟踪：插件未启用，或跟踪已在运行中");
	}
}

static void _AddClientCvar(const char[] cvar, bool hasMin, float min, bool hasMax, float max, int action)
{
	if (ClientSettingsCheckTimer != null) {
		PrintToServer("比赛进行中无法添加新的客户端参数");

		if (IsDebugEnabled()) {
			LogMessage("[%s] Attempt to track new cvar %s during a match!", CLS_MODULE_NAME, cvar);
		}

		return;
	}

	if (!(hasMin || hasMax)) {
		Debug_LogError(CLS_MODULE_NAME, "Client CVar %s specified without max or min", cvar);
		return;
	}

	if (hasMin && hasMax && max < min) {
		Debug_LogError(CLS_MODULE_NAME, "Client CVar %s specified max < min (%f < %f)", cvar, max, min);
		return;
	}

	if (strlen(cvar) >= CLS_CVAR_MAXLEN) {
		Debug_LogError(CLS_MODULE_NAME, "CVar Specified (%s) is longer than max cvar length (%d)", cvar, CLS_CVAR_MAXLEN);
		return;
	}

	int iSize = ClientSettingsArray.Length;

	CLSEntry newEntry;
	for (int i = 0; i < iSize; i++) {
		ClientSettingsArray.GetArray(i, newEntry, sizeof(newEntry));
		if (strcmp(newEntry.CLSE_cvar, cvar, false) == 0) {
			Debug_LogError(CLS_MODULE_NAME, "Attempt to track CVar %s, which is already being tracked.", cvar);
			return;
		}
	}

	newEntry.CLSE_hasMin = hasMin;
	newEntry.CLSE_min = min;
	newEntry.CLSE_hasMax = hasMax;
	newEntry.CLSE_max = max;
	newEntry.CLSE_action = action;
	strcopy(newEntry.CLSE_cvar, CLS_CVAR_MAXLEN, cvar);

	if (IsDebugEnabled()) {
		LogMessage("[%s] Tracking Cvar %s Min %d %f Max %d %f Action %d", CLS_MODULE_NAME, cvar, hasMin, min, hasMax, max, action);
	}

	ClientSettingsArray.PushArray(newEntry, sizeof(newEntry));
}
