/*
 *	l4d2_pipebomb_duration - 土制炸弹引诱时长 = 基准时长 + 偏移量（默认 15 + 0 = 15 秒），无输出
 *
 *	做法：启动 / 每次配置执行 / 换图 / 相关 cvar 变化时，把 pipe_bomb_timer_duration
 *	写成 l4d2_pipebomb_duration_base + l4d2_pipebomb_duration_offset。
 *	注意：pipe_bomb_timer_duration 的引擎默认值是 6 秒（不是 15），必须显式下发。
 *	插件卸载时静默恢复引擎默认值。
 *
 *	不注册 cfg（不用 AutoExecConfig），参数由模式配置指定；不打印任何文字。
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>

#define PLUGIN_VERSION "1.1.0"

#define PIPE_BASE_DEFAULT    "15.0"
#define PIPE_OFFSET_DEFAULT  "0.0"
#define PIPE_DURATION_RANGE  60.0

ConVar g_hTarget;
ConVar g_hEnable;
ConVar g_hBase;
ConVar g_hOffset;
bool   g_bApplied;

public Plugin myinfo =
{
	name = "l4d2_pipebomb_duration",
	author = "apples1949",
	description = "土制炸弹引诱时长 = 基准时长 + 偏移（默认 15 秒），无输出",
	version = PLUGIN_VERSION,
	url = "https://github.com/apples1949"
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	if (GetEngineVersion() != Engine_Left4Dead2)
		return APLRes_SilentFailure;

	return APLRes_Success;
}

public void OnPluginStart()
{
	g_hTarget = FindConVar("pipe_bomb_timer_duration");
	if (g_hTarget == null)
		SetFailState("找不到 pipe_bomb_timer_duration");

	g_hEnable = CreateConVar("l4d2_pipebomb_duration_enable", "1",
		"1=把土雷引诱时长设为「基准时长+偏移」；0=不处理", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_hBase = CreateConVar("l4d2_pipebomb_duration_base", PIPE_BASE_DEFAULT,
		"土雷引诱基准时长（秒）；实际时长 = base + offset", FCVAR_NOTIFY,
		true, 0.0, true, PIPE_DURATION_RANGE);
	g_hOffset = CreateConVar("l4d2_pipebomb_duration_offset", PIPE_OFFSET_DEFAULT,
		"在基准时长上增加的秒数（可为负）", FCVAR_NOTIFY,
		true, -PIPE_DURATION_RANGE, true, PIPE_DURATION_RANGE);

	// confogl 的 confogl_setcvars 在加载链最末尾才写值，且与本插件的 OnConfigsExecuted
	// 先后顺序不固定；挂变化钩子后，无论 base/offset 何时被写入都会立即重算。
	g_hEnable.AddChangeHook(OnSettingChanged);
	g_hBase.AddChangeHook(OnSettingChanged);
	g_hOffset.AddChangeHook(OnSettingChanged);

	ApplyDuration();
}

public void OnConfigsExecuted()
{
	ApplyDuration();
}

public void OnMapStart()
{
	ApplyDuration();
}

public void OnPluginEnd()
{
	if (g_bApplied)
	{
		g_hTarget.RestoreDefault(false, false);
		g_bApplied = false;
	}
}

void OnSettingChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
	ApplyDuration();
}

void ApplyDuration()
{
	if (g_hTarget == null || g_hEnable == null || g_hBase == null || g_hOffset == null)
		return;

	if (!g_hEnable.BoolValue)
		return;

	float fWant = g_hBase.FloatValue + g_hOffset.FloatValue;
	if (fWant < 0.0)
		fWant = 0.0;

	if (g_hTarget.FloatValue != fWant)
		g_hTarget.SetFloat(fWant, false, false);

	g_bApplied = true;
}
