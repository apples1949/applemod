/*
*	Anti Rush
*	Copyright (C) 2024 Silvers
*
*	This program is free software: you can redistribute it and/or modify
*	it under the terms of the GNU General Public License as published by
*	the Free Software Foundation, either version 3 of the License, or
*	(at your option) any later version.
*
*	This program is distributed in the hope that it will be useful,
*	but WITHOUT ANY WARRANTY; without even the implied warranty of
*	MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
*	GNU General Public License for more details.
*
*	You should have received a copy of the GNU General Public License
*	along with this program.  If not, see <https://www.gnu.org/licenses/>.
*/

#define PLUGIN_VERSION 		"1.23.4-12v12"
#define DEBUG_BENCHMARK		0			// 0=Off. 1=Benchmark logic function.

/*======================================================================================
	Plugin Info:

*	Name	:	[L4D & L4D2] Anti Rush
*	Author	:	SilverShot, X光, apples1949
*	Descrp	:	Slowdown or teleport rushers and slackers back to the group. Uses flow distance for accuracy.
*	Link	:	https://forums.alliedmods.net/showthread.php?t=322392
*	Plugins	:	https://sourcemod.net/plugins.php?exact=exact&sortby=title&search=1&author=Silvers

========================================================================================
	Change Log:

12v12 (2026-12-05) 修改 (需求: 指定地图整张图完全不限制跑图):
	- 新增 l4d_anti_rush_skip_maps: 逗号分隔的地图名单, 命中的地图从进图到换图完全不判定
	  跑图、不限速、不传送、不发任何跑图/传送提示(其余插件功能不受影响).
	- 名单支持完整地图名(c1m4_atrium)或只写前缀(c1m4, 只按 "_" 边界匹配, 不会误配 c1m40).
	  默认名单: c1m4,c2m5,c4m4,c6m3,c7m3,c8m3,c11m5,c14m2.
	- 名单在 OnMapStart / round_start / cvar 变更时重算(g_bSkipMap), 不在每秒的 TimerTest 里解析字符串.
	- 命中名单时走与 l4d_anti_rush_allow=0 完全相同的禁用路径(撤限速、删 timer、解事件钩子),
	  所以整张图不会有任何限制残留.

12v12 1.23.4 修改 (需求: c1m2 开启无限尸潮事件时, 暂时取消跑图限制; 没有无限尸潮时正常限制):
	- 新增「无限尸潮期间暂停跑图判定」: TimerTest 里多一个暂停条件 HordePauseActive().
	  尸潮期间: 已有限速全部解除(ResetSlowdown), 不挂 PreThinkPost, 不再计算 lead/behind,
	  不发任何「跑图/传送」提示, 也不会有新的限速 —— 尸潮结束后的下一 tick 自动回到原有判定,
	  不需要任何开关重置. 「AI 生还者离队自动传送」不跟着停(它不是"限制", 尸潮里更需要把
	  落后的 bot 拉回队伍), 采样逻辑照常跑.
	- 判据照抄本仓库已长期在用的 l4d2_horde_equaliser / l4d2_horde: 取 CDirector 的 natural mob spawn
	  CountdownTimer(L4D2Direct_GetMobSpawnTimer), 已启动且剩余 <= 10 秒即视为「正在刷尸潮」
	  (IsInfiniteHordeActive). 依据: onslaught 类脚本(c1_gunshop_onslaught_rework.nut 的
	  MobSpawnMinTime/MaxTime = 3/4)会不断 Director.ResetMobTimer() 把该计时器压到 10 秒以内,
	  所以这个判据跟着事件走, 事件一停计时器回到 z_mob_spawn_*_interval_normal(本模式 3600 秒), 自动为假.
	  没有去看 GetGameTime/脚本变量, 也不订阅事件, 因此不依赖任何地图脚本细节.
	- 判据刚变假的 HORDE_FREE_HOLD(3 秒)内仍算尸潮中: 两波尸潮之间的空档/计时器一瞬间被 invalidate
	  不会让限速闪回来(否则玩家速度上限会每秒抖一次).
	- 只在对局里真的会出无限尸潮的地图启用: 新增 l4d_anti_rush_horde_maps(默认 "c1m2_streets"),
	  逗号分隔的地图名白名单, 空 = 全部地图都启用. 名单在 OnMapStart / round_start 各算一次(g_bHordeMap),
	  不在每秒的 TimerTest 里反复解析字符串.
	- 新增 cvar: l4d_anti_rush_horde_free(默认 1; 0=旧行为, 无限尸潮期间照常判定跑图).
	- 运行期依赖复核: L4D2Direct_GetMobSpawnTimer / CTimer_HasStarted / CTimer_GetRemainingTime 在
	  left4dhooks.inc 里都是 MarkNativeAsOptional, 所以 OnAllPluginsLoaded 用 NtvAvailable 复核一遍;
	  缺任何一个就整条规则停用并写一条日志(不会崩服, 也不会在 TimerTest 里抛错打断整轮检测).

12v12 1.23.3 修改 (需求: 玩家跑图被限速时, 往回退的过程中不再限制速度):
	- 被限速(l4d_anti_rush_type=1)期间, 若该生还者正在「往回退」(flow 距离朝队伍方向变小),
	  暂停施加限速并把速度上限写回「施加限速之前引擎自己的那个值」; 重新往前跑后自动恢复限速.
	- 恢复用的原值取自限速生效前的 m_flMaxspeed, 绝不硬编码 250/300, 所以不会留下永久加速 buff.
	- 判据只看 flow 距离的趋势(TimerTest 每秒一次的采样), 不看视角/速度向量:
	  被 Smoker 拖、被 Charger 撞、被 Tank 打飞这些瞬时位移不会误判(而且被控状态本来就被
	  CanPunishSurvivor 挡掉了). 滞回: 要连续 2 个采样点(≈2 秒)都在回退才撤限速,
	  但只要 1 个采样点确认在往前跑就立刻恢复限速 —— 易出难进, 不会给跑图的人白送速度.
	- 与 lead <= l4d_anti_rush_range_lead 的原有解除路径互不干扰: 回到队伍附近仍走原来那条路.
	- 新增 cvar: l4d_anti_rush_retreat_free(默认 1; 0=旧行为, 回退也照样限速).

12v12 1.23.2 修改:
	- "AI 生还者离队自动传送"新增"传送冷却": 同一个 AI 生还者两次落后/离队传送之间至少间隔
	  l4d2_anti_rush_bot_teleport_cooldown 秒(默认 30.0, 最小值用 CreateConVar 的 min 参数钳到 30.0,
	  管理员只能调大不能调小, 因为需求是"至少半分钟").
	  之前只有"检测节流"(l4d2_anti_rush_bot_interval, 默认 1.0 秒, 只管多久重新检测一次), 没有传送冷却,
	  所以跳图/队友移动/流距离抖动时同一个 bot 可能每秒被传送一次.
	  两套节流互相独立: 冷却期内照常检测并更新检测节流时间, 只是不再真的传送.
	- 新增 cvar: l4d2_anti_rush_bot_teleport_cooldown(默认 30.0 秒, 最小 30.0).
	- 回合重置(ResetClient)时一并清掉冷却计时, 新回合的第一次传送不受上一回合拖累.
	- 例外: TimerTest 里"本 tick 不再跑图 → 撤限速"那次 ResetClient 传 keepBotTeleportCooldown = true 保留冷却,
	  否则领先的 bot 刚被传送、下一 tick 限速一解除, 冷却就被清空, 又退回"每秒可传送一次".

12v12 1.23.1 新增:
	- 新增"AI 生还者离队自动传送": team 2 且 IsFakeClient(没被玩家接管)的生还者, 与"队伍参考点"(采样里除它
	  自己以外全体存活生还者的平均 flow 距离)相差超过 l4d2_anti_rush_bot_range 时, 直接传送到离它最近的
	  存活队友身边. 不管落在队伍后面还是跑在队伍前面都算. 原有 rusher/slacker 判定与处罚(l4d_anti_rush_type)
	  一律不动, 只是多了一条并行规则.
	- 新增 cvar: l4d2_anti_rush_bot_teleport(默认 1, 开关) / l4d2_anti_rush_bot_range(默认 1500.0 Hammer
	  单位, 约 38 米) / l4d2_anti_rush_bot_interval(默认 1.0 秒, 检测节流, 最小 1.0).
	- 倒地/挂边/死亡/被控/救人中/电梯内/在安全屋内的 AI 生还者一律跳过; l4d_anti_rush_tanks = 0 时坦克
	  在场同样暂停这条新规则(沿用 TimerTest 开头的整体暂停).
	- 安全屋判定依赖 left4dhooks 的 L4D_IsInFirstCheckpoint / L4D_IsInLastCheckpoint, 运行期缺失时自动停用
	  该规则并写日志(不会崩服), 详见 OnAllPluginsLoaded.

12v12 1.23 新增:
	- 拦截跑图时新增"其他提示输出"，原聊天提示保留不改：屏幕中央提示文本(PrintHintText，
	  含领先米数、需后退米数、已持续秒数)、提示音效 "ui/beep_error01.wav"、生还者全队简短聊天提示。
	- 新增 cvar: l4d_anti_rush_hint / l4d_anti_rush_sound / l4d_anti_rush_notify_time /
	  l4d_anti_rush_team_notify / l4d_anti_rush_team_notify_time，可分别关闭与调节节流。
	- 节流: 同一玩家的屏幕提示+音效每 notify_time 秒最多一次(默认 2.0)；
	  全队提示只在玩家"刚开始被拦"时发一次，且全局每 team_notify_time 秒最多一条(默认 5.0)。
	- 拦截判定逻辑(距离/限速/传送)未改动。

12v12 1.22 修复:
	- 只在对抗模式运行；按全部有效存活身体的平均 flow 判定，治疗/救人不再改变统计样本。
	- 修复模式掩码缓存翻转；坦克暂停、无效 flow、半场重置统一解除限速。
	- 同步瘸腿速度 CVar，限速只降低速度，不覆盖更低的引擎速度。

12v12 (applemod) - 定制修改:
	- 限速值改为黄血瘸腿速度: 引擎 cvar "survivor_limp_walk_speed" = 85, 故 "l4d_anti_rush_slow" 默认 85.0 (原 100.0).
	  运行时还会读取 survivor_limp_walk_speed, 若它比 l4d_anti_rush_slow 更低则以它为准, 保证限速不超过黄血瘸腿速度.
	- 坦克存活时不限速: "l4d_anti_rush_tanks" 默认值由 1 改为 0 (0=有坦克时暂停防跑图). 需要坦克在场也限速时设为 1.
	- 不生成 cfg (AutoExecConfig 保持注释), 全部行为由代码内默认值决定.
	- 修正 TimerTest 中 CheckCommandAccess 误用未初始化变量 client 的问题.

12v12 (applemod) - 阈值与处罚行为调整:
	- "l4d_anti_rush_range_lead" 默认值 3000.0 -> 1500.0 (更早介入跑图).
	- "l4d_anti_rush_range_last" 默认值 2500.0 -> 0.0, 并重新定义语义:
	  0.0 = 不按距离做落后判定 (默认, 只按 range_lead 判定跑图); 大于 0 时才启用落后判定.
	  原版 "0.0=关闭" 与新默认值是同一含义, 因此不再冲突.
	  注意: range_lead/warn_last/warn_lead 的 CreateConVar 最小值限制已移除, 否则填 0 会被引擎抬到 1500
	  而无法关闭; 非 0 但小于 1500 的值仍在 GetCvars() 内部被抬到 1500 (MINIMUM_RANGE).
	- 倒地(incapacitated)/挂边(hanging from ledge) 的幸存者一律计入队伍平均流距离, 不再豁免:
	  删除原 cvar "l4d_anti_rush_incapped" (原语义为"倒地人数达到 N 人后才开始忽略倒地者",
	  与"倒地者不能被豁免"直接冲突, 且找不到第二种自洽语义); 现在没有任何开关可以把倒地者排除出距离计算.
	- 检测到跑图即刻限速: 去掉原版"必须 flow 比上一 tick 更大才挂限速钩子"的判断
	  (该判断会导致坦克战后 / 有效人数不足后 / 失去 flow 后 g_bInhibit 已清而 g_fLastFlow 仍是旧值,
	  玩家明明在跑图却永远不再被限速). 现在一旦判定领先超过 range_lead, 立刻挂 SDKHook_PreThinkPost
	  并当场写 m_flMaxspeed = l4d_anti_rush_slow (= 瘸腿速度), 不等下一帧、不等警告;
	  每个 tick 结束时统一解除"本 tick 未被判定为跑图"的限速, 不再依赖 flow 增减猜测.
	- 落后玩家不再弹出"落后传送回队伍"菜单: 删除菜单本体 BackwardTransmissionMenu 及其处理函数
	  与全局 g_fPos, 只保留聊天提示. 配合 range_last 默认 0.0, 默认配置下不会出现任何落后传送面板.
	- "l4d_anti_rush_warn_last" / "l4d_anti_rush_warn_lead" 默认值改为 0.0 (关闭预提示):
	  预提示只有在 warn_* < range_* 时才可能触发, 而 range_lead 默认已是紧阈值 1500,
	  内部又有 1500 的最小值抬升, 默认不可能形成预提示区间, 故默认关闭;
	  需要"先提示后处罚"时把 range_lead 调大, 再把 warn_lead 设在两者之间.
	- 聊天提示改为受 warn_time 控制: warn_time = 0 时不再发送任何提示 (原版会在 0 时每次都发).
	- 全部 cvar 说明改写为中文, 写清默认值含义与关闭方式.

1.21 (28-Jan-2024)
	- Fixed memory leak caused by clearing StringMap/ArrayList data instead of deleting.

1.20 (10-Jan-2024)
	- Changed the plugins on/off/mode cvars to use the "Left 4 DHooks" method instead of creating an entity.

1.19 (10-Mar-2023)
	- Added cvar "l4d_anti_rush_health" to hurt players who are rushing. Requested by "Voevoda".
	- Changed cvar "l4d_anti_rush_type" to allow disabling teleport or slowdown, to only enable health drain.
	- Translation phrases updated to support the health drain only type. Thanks to "Voevoda" and "HarryPotter" for updating Russian and Chinese translations.

1.18 (01-Jun-2022)
	- L4D1: Fixed throwing errors.
	- L4D2: Added map "c5m5_bridge" to the data config.

1.17 (04-Dec-2021)
	- Changes to fix warnings when compiling on SourceMod 1.11.

1.16 (19-Oct-2021)
	- Plugin now ignores players who are being healed or revived, or players healing or reviving someone. Requested to "Psyk0tik".

1.15 (09-Sep-2021)
	- Fixed the last update breaking the plugin in L4D1.

1.14 (25-Aug-2021)
	- Plugin now ignores players being carried by the Charger. Thanks to "Darkwob" for reporting.

1.13 (30-Jun-2021)
	- Plugin now ignores players inside elevators.

1.12 (16-Jun-2021)
	- L4D1: Fixed throwing errors about missing property "m_type". Thanks to "Dragokas" for reporting.

1.11 (20-Apr-2021)
	- Added cvars "l4d_anti_rush_flags" and "l4d_anti_rush_ignore" to make players with certain flags immune to the plugins actions. Requested by "Shadowart".

1.10a (12-Apr-2021)
	- Updated data config "data/l4d_anti_rush.cfg" with new triggers. Thanks to "jeremyvillanueva" for providing.

1.10 (23-Mar-2021)
	- Cleaning source code from last update.
	- Fixed potentially using the wrong "add" range from the config.

1.9 (22-Mar-2021)
	- Added optional config "data/l4d_anti_rush.cfg" to extend the trigger detection range during certain crescendo events. Requested by "SilentBr".

1.8 (09-Oct-2020)
	- Changed cvar "l4d_anti_rush_finale" to allow working in Gauntlet type finales only. Thanks to "Xanaguy" for requesting.
	- Renamed cvar "l4d_anti_rush_inacpped" to "l4d_anti_rush_incapped" fixing spelling mistake.

1.7 (09-Oct-2020)
	- Added cvar "l4d_anti_rush_tanks" to control if the plugins active when any tank is alive.
	- Fixed not resetting slowdown on team change or player death (optimization).

1.6 (15-Jul-2020)
	- Optionally added left4dhooks forwards "L4D_OnGetCrouchTopSpeed" and "L4D_OnGetWalkTopSpeed" to modify speed when walking or crouched.
	- Uncomment the section and recompile if you want to enable. Only required to slowdown players more than default.
	- Thanks to "SilentBr" for reporting.

1.5 (10-May-2020)
	- Added Traditional Chinese and Simplified Chinese translations. Thanks to "fbef0102".
	- Extra checks to prevent "IsAllowedGameMode" throwing errors.
	- Various changes to tidy up code.

1.4 (10-Apr-2020)
	- Added Hungarian translations. Thanks to "KasperH" for providing.
	- Added Russian translations. Thanks to "Dragokas" for updating with new phrases.
	- Added cvar "l4d_anti_rush_incapped" to ignored incapped players from being used to calculate rushers or slackers distance.
	- Added cvars "l4d_anti_rush_warn_last" and "l4d_anti_rush_warn_lead" to warn players about being teleported or slowed down.
	- Added cvar "l4d_anti_rush_warn_time" to control how often someone is warned.
	- Removed minimum value being set for "l4d_anti_rush_range_lead" cvar which prevented turning off lead feature.
	- The cvars "l4d_anti_rush_range_last" and "l4d_anti_rush_range_lead" minimum values are now set internally (1500.0).
	- Translation files and plugin updated.

1.3 (09-Apr-2020)
	- Added reset slowdown in case players are out-of-bound or have invalid flow distances to calculate the range.
	- Increased minimum value of "l4d_anti_rush_range_lead" cvar from 500.0 to 1000.0.
	- Removed minimum value being set for "l4d_anti_rush_range_last" cvar. Thanks to "Alex101192" for reporting.

1.2 (08-Apr-2020)
	- Added cvar "l4d_anti_rush_finale" to allow or disallow the plugin in finales.

1.1 (07-Apr-2020)
	- Changed how the plugin functions. Now calculates rushers/slackers by their flow distance to the nearest half of Survivors.
	- Fixed not accounting for multiple rushers with "type 2" setting.
	- Fixed "IsAllowedGameMode" from throwing errors when the "_tog" cvar was changed before MapStart.

======================================================================================*/

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
//#include <sdktools>
//#include <sdkhooks>
#include <left4dhooks>

#if DEBUG_BENCHMARK
#include <profiler>
Handle g_Prof;
float g_fBenchMin;
float g_fBenchMax;
float g_fBenchAvg;
float g_iBenchTicks;
#endif

#define CVAR_FLAGS			FCVAR_NOTIFY
#define MINIMUM_RANGE		1500.0			// Minimum range for last and lead cvars.
#define EVENTS_CONFIG		"data/l4d_anti_rush.cfg"
#define LIMP_WALK_SPEED		85.0			// 黄血(瘸腿)移动速度 = 引擎 cvar "survivor_limp_walk_speed" 默认值 (survivor_limp_health = 40 以下进入瘸腿).
#define SOUND_INTERCEPT		"ui/beep_error01.wav"	// 拦截提示音: 引擎自带 UI 音效, 与本仓库 l4d_votes_5_VS 使用的是同一个文件.
#define METERS_PER_UNIT		0.0254			// flow 距离单位是 Hammer 单位(约 1 英寸), 乘此系数换算成米给玩家看.
#define BOT_TELEPORT_OFFSET	20.0		// AI 生还者传送落点相对队友的小偏移(Hammer 单位, 20 约 0.5 米), 避免与队友完全同点互相推挤.
#define BOT_MIN_SAMPLES		2			// AI 传送规则最少采样人数(含该 bot 自己): 少于 2 人说明没有队友可传, 规则不动作.
#define BOT_TELEPORT_COOLDOWN_MIN	30.0	// AI 传送冷却下限(秒): 需求是"两次传送至少间隔半分钟", 用 CreateConVar 的 min 参数钳死, 管理员只能调大.
// 12v12 1.23.3: 「回退时不限速」的判定参数(长度单位 Hammer 单位, 时间单位秒).
// 采样节拍就是 TimerTest 的 1.0 秒, 所以下面的秒数实际按"几个采样点"生效:
//   RETREAT_HOLD_MIN 1.2 秒 → 连续 2 个采样点都在往回走才算真回退
//     (滤掉 Charger 撞飞 / Tank 一拳 / 单次击退这种一次性位移);
//   RETREAT_FORWARD_MIN 0.5 秒 → 1 个采样点确认在往前跑就立刻恢复限速.
#define RETREAT_DROP_MIN		80.0	// 相对本次限速期间的 flow 峰值至少往回走这么远才算「在回退」(约 2 米; 限速期间速度只有 85/秒, 80 正好是 1 个采样点的量级)
#define RETREAT_HOLD_MIN		1.2		// 「在回退」必须持续这么久才真正撤限速
#define RETREAT_FORWARD_MIN		0.5		// 「重新往前跑」持续这么久就恢复限速
// 12v12 1.23.4: 「无限尸潮期间暂停跑图判定」相关常量.
// 判据与 l4d2_horde_equaliser / l4d2_horde 的 IsInfiniteHordeActive() 完全一致:
// 自然尸潮计时器(L4D2Direct_GetMobSpawnTimer)已启动且剩余 <= 10 秒 => 正在刷尸潮.
// onslaught 脚本会不断 Director.ResetMobTimer() 把它压回几秒, 所以整个事件期间该判据都成立;
// 事件结束后计时器回到 z_mob_spawn_*_interval_normal(本模式 3600 秒), 判据自动为假.
#define HORDE_FREE_COUNTDOWN	10		// 尸潮计时器剩余秒数阈值(<= 该值视为尸潮进行中)
#define HORDE_FREE_HOLD			3.0		// 判据短暂为假时仍继续暂停的宽限(秒), 防止每波之间的空档把限速闪回来
#define HORDE_MAPS_LEN			256		// l4d_anti_rush_horde_maps 缓存长度
#define SKIP_MAPS_LEN			256		// l4d_anti_rush_skip_maps 缓存长度

ConVar g_hCvarAllow, g_hCvarMPGameMode, g_hCvarModes, g_hCvarModesOff, g_hCvarModesTog, g_hCvarFinale, g_hCvarFlags, g_hCvarIgnore, g_hCvarPlayers, g_hCvarRangeLast, g_hCvarRangeLead, g_hCvarSlow, g_hCvarTank, g_hCvarType, g_hCvarWarnLast, g_hCvarWarnLead, g_hCvarWarnTime, g_hCvarLimpSpeed;
ConVar g_hCvarHint, g_hCvarSound, g_hCvarNotifyTime, g_hCvarTeamNotify, g_hCvarTeamNotifyTime;
// 12v12 新增: AI 生还者(没被玩家接管)离队自动传送的 cvar.
ConVar g_hCvarBotTeleport, g_hCvarBotRange, g_hCvarBotInterval, g_hCvarBotCooldown;
// 12v12 1.23.3 新增: 回退时不限速的开关.
ConVar g_hCvarRetreatFree;
// 12v12 1.23.4 新增: 无限尸潮期间暂停跑图判定.
ConVar g_hCvarHordeFree, g_hCvarHordeMaps;
// 12v12 (2026-12-05) 新增: 整张图完全不限制跑图的地图名单.
ConVar g_hCvarSkipMaps;
float g_fCvarRangeLast, g_fCvarRangeLead, g_fCvarSlow, g_fCvarWarnLast, g_fCvarWarnLead, g_fCvarWarnTime;
float g_fCvarNotifyTime, g_fCvarTeamNotifyTime;
int g_iCvarFinale, g_iCvarFlags, g_iCvarIgnore, g_iCvarPlayers, g_iCvarTank, g_iCvarType;
int g_iCvarHint, g_iCvarSound, g_iCvarTeamNotify;
// 12v12 新增: AI 生还者离队传送规则的 cvar 缓存值与运行期 native 可用性.
int g_iCvarBotTeleport;
float g_fCvarBotRange, g_fCvarBotInterval;
float g_fCvarBotCooldown;				// 传送冷却(秒): 同一个 AI 生还者两次传送之间的最短间隔, 最小被 cvar 钳到 BOT_TELEPORT_COOLDOWN_MIN.
// 12v12 1.23.3 新增: 回退时不限速.
int g_iCvarRetreatFree;					// 1=被限速期间回退就撤限速(默认), 0=旧行为(回退也照样限速)
// 12v12 1.23.4: 无限尸潮期间暂停跑图判定的状态.
int g_iCvarHordeFree;					// 1=无限尸潮期间暂时取消跑图限制(默认), 0=旧行为(照常判定)
char g_sHordeMaps[HORDE_MAPS_LEN];		// l4d_anti_rush_horde_maps 的原值(仅用于日志/诊断)
bool g_bHordeMap;						// 当前地图在 horde_maps 白名单里(空名单 = 全部地图都算)
// 12v12 (2026-12-05): 整张图完全不限制跑图的名单与当前地图命中状态.
char g_sSkipMaps[SKIP_MAPS_LEN];		// l4d_anti_rush_skip_maps 的原值
bool g_bSkipMap;						// 当前地图在 skip_maps 名单里(整张图停用跑图判定/限速/传送)
bool g_bNtvHorde;						// L4D2Direct_GetMobSpawnTimer / CTimer_* 是否都可用(OnAllPluginsLoaded 复核)
float g_fHordeHoldUntil;				// 尸潮判据的宽限截止时刻: 判据刚变假之后的 HORDE_FREE_HOLD 秒内仍算暂停
bool g_bNtvCheckpoint, g_bNtvWarp;
bool g_bCvarAllow, bCvarAllow, g_bMapStarted, g_bLeft4Dead2;

bool g_bInhibit[MAXPLAYERS+1];
float g_fExecute[MAXPLAYERS+1], g_fHintWarn[MAXPLAYERS+1];
Handle g_hTimer;

// 12v12: 新增提示输出(屏幕文本/音效/全队聊天)的状态, 与原聊天提示的 g_fExecute 分开计时, 互不影响.
float g_fNotify[MAXPLAYERS+1];		// 该玩家上次屏幕提示+音效的时间, 节流用
float g_fRushSince[MAXPLAYERS+1];	// 该玩家本次被拦截的起始游戏时间(用于"已持续 N 秒")
bool g_bRushState[MAXPLAYERS+1];	// 是否连续处于被拦截状态(用于识别"刚开始被拦"这一状态变化)
bool g_bNotified[MAXPLAYERS+1];		// 本次拦截是否已发过"全队简短提示", 只在状态变化时发一次
bool g_bIntercepted[MAXPLAYERS+1];	// 本 tick 是否被判为跑图拦截(用于 tick 末清理上面三个状态)
float g_fTeamNotifyTime;			// 全队简短提示的全局上次发送时间(所有玩家共用, 防多人同时触发刷屏)
// 12v12 新增: AI 生还者离队传送的状态.
float g_fBotNextCheck[MAXPLAYERS+1];	// 该 AI 生还者下次允许检测的游戏时间(按 l4d2_anti_rush_bot_interval 节流)
// 12v12 1.23.2 新增: 传送冷却状态 —— 和上面的 g_fBotNextCheck 是两套完全独立的节流:
//   g_fBotNextCheck  = "检测节流", 决定多久重新算一次距离(默认 1.0 秒), 冷却期内它照常更新;
//   g_fBotNextTeleport = "传送冷却", 决定同一个 bot 最短多久能被真正传送一次(默认 30.0 秒).
// 分开存的原因: 若复用同一个变量, 冷却期会把检测也一起停掉, 队伍移动后 bot 该被拉回时反而判不出来.
float g_fBotNextTeleport[MAXPLAYERS+1];	// 该 AI 生还者下次允许被传送的最早游戏时间
float g_fBotNotifyTime;				// AI 传送提示的全局上次发送时间(与全队提示分开计时, 但共用同一个间隔 cvar)
// 12v12 1.23.3 新增: 「回退时不限速」的状态.
// 判定素材全部复用 TimerTest 每秒那一次 flow 采样, 不额外扫玩家、也不看视角/速度向量.
float g_fSpeedBase[MAXPLAYERS+1];	// 施加限速前引擎自己的 m_flMaxspeed 原值(0=还没记录), 恢复时写回它, 绝不硬编码 250/300
float g_fFlowPeak[MAXPLAYERS+1];	// 本次被限速期间该玩家 flow 的最高点(回退 = 相对峰值往回走)
float g_fFlowLast[MAXPLAYERS+1];	// 上一个采样点的 flow 值
float g_fFlowAt[MAXPLAYERS+1];		// 上一个采样点的游戏时间(算 dt 用; 0=还没有采样点)
float g_fRetreatHold[MAXPLAYERS+1];	// 连续观察到「在往回退」的累计秒数
float g_fForwardHold[MAXPLAYERS+1];	// 回退状态下连续观察到「重新往前跑」的累计秒数
bool g_bRetreat[MAXPLAYERS+1];		// 已确认在回退: PreThinkPost 期间不施加任何限速
bool g_bSpeedRestored[MAXPLAYERS+1];// 本次回退是否已经把原值写回去过(只写一次, 不跟引擎抢每一 tick)

char g_sMap[PLATFORM_MAX_PATH];
bool g_bFoundMap;
bool g_bEventStarted;
float g_fEventExtended;

ArrayList g_hElevators;

// ====================================================================================================
//					PLUGIN INFO / START / END
// ====================================================================================================
public Plugin myinfo =
{
	name = "[L4D & L4D2] Anti Rush (12v12)",
	author = "SilverShot, X光, apples1949",
	description = "Slowdown or teleport rushers and slackers back to the group. Uses flow distance for accuracy. 12v12 定制: 限速值取黄血瘸腿速度, 坦克存活时暂停, 拦截时增加屏幕/音效/全队提示. 基于 SilverShot 的 Anti Rush.",
	version = PLUGIN_VERSION,
	url = "https://forums.alliedmods.net/showthread.php?t=322392"
}

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	EngineVersion test = GetEngineVersion();

	if (test == Engine_Left4Dead)
		g_bLeft4Dead2 = false;
	else if (test == Engine_Left4Dead2)
		g_bLeft4Dead2 = true;
	else
	{
		strcopy(error, err_max, "Plugin only supports Left 4 Dead 1 & 2.");
		return APLRes_SilentFailure;
	}

	return APLRes_Success;
}

public void OnPluginStart()
{
	RegAdminCmd("sm_fpt", CmdAntiRush, ADMFLAG_ROOT, "插件开关.");
	CreateConVar("l4d_anti_rush_version", PLUGIN_VERSION, "Anti Rush plugin version.", FCVAR_NOTIFY|FCVAR_DONTRECORD);

	g_hCvarAllow =		CreateConVar("l4d_anti_rush_allow",			"1",							"插件总开关. 0=关闭(解除所有限速并停用检测), 1=启用. 默认 1.", CVAR_FLAGS);
	g_hCvarModes =		CreateConVar("l4d_anti_rush_modes",			"",								"白名单: 只在这些游戏模式下启用插件. 逗号分隔多个模式名, 空=不限制. 默认空.", CVAR_FLAGS);
	g_hCvarModesOff =	CreateConVar("l4d_anti_rush_modes_off",		"",								"黑名单: 在这些游戏模式下禁用插件. 逗号分隔多个模式名, 空=无. 默认空.", CVAR_FLAGS);
	g_hCvarModesTog =	CreateConVar("l4d_anti_rush_modes_tog", "4", "模式掩码: 0=不额外限制, 1=战役, 2=生还者, 4=对抗, 8=清道夫. 本构建仅用于对抗模式, 默认 4.", CVAR_FLAGS);
	g_hCvarFinale =		CreateConVar("l4d_anti_rush_finale",		g_bLeft4Dead2 ? "1" : "0",		"救援关是否生效. 0=救援关不生效, 1=全部救援关生效(默认), 2=仅 Gauntlet 类型救援关(L4D2).", CVAR_FLAGS);
	g_hCvarFlags =		CreateConVar("l4d_anti_rush_flags",			"",								"豁免: 拥有这些管理标志位的玩家既不会被限速也不会被传送. 填标志字符串(如 \"z\"), 空=无人豁免. 默认空.", CVAR_FLAGS);
	g_hCvarIgnore =		CreateConVar("l4d_anti_rush_ignore",		"0",							"配合 flags 使用. 0=默认, 被豁免的玩家不计入队伍平均距离; 1=仍把被豁免玩家计入平均距离.", CVAR_FLAGS);
	g_hCvarPlayers =	CreateConVar("l4d_anti_rush_players",		"3",							"检测门槛: 存活幸存者(含倒地/挂边)少于该人数时插件不判定跑图, 并解除全部限速. 最小 3. 默认 3.", CVAR_FLAGS, true, 3.0);
	g_hCvarRangeLast =	CreateConVar("l4d_anti_rush_range_last",	"0.0",							"落后判定距离: 某人落后队伍平均流距离超过多少才算落后. 0.0=不按距离判定落后(默认, 只判定跑图); 大于 0 才启用落后判定, 非 0 值最小 1500.", CVAR_FLAGS);
	g_hCvarRangeLead =	CreateConVar("l4d_anti_rush_range_lead",	"1500.0",						"跑图判定距离: 某人领先队伍平均流距离超过多少即判定为跑图. 0.0=关闭跑图判定; 非 0 值最小 1500. 默认 1500.", CVAR_FLAGS);
	g_hCvarSlow =		CreateConVar("l4d_anti_rush_slow",			"85.0",							"被判定跑图后立即限制到的最大移动速度. 默认 85.0 = 黄血瘸腿速度(引擎 cvar \"survivor_limp_walk_speed\"). 实际生效值不会超过 survivor_limp_walk_speed. 最小 20.0.", CVAR_FLAGS, true, 20.0);
	g_hCvarTank =		CreateConVar("l4d_anti_rush_tanks",			"0",							"坦克存活时是否照常判定. 0=坦克存活时暂停防跑图并解除已有减速(默认), 1=坦克在场也照常限速/传送.", CVAR_FLAGS);
	g_hCvarRetreatFree =	CreateConVar("l4d_anti_rush_retreat_free",	"1",							"被限速期间该生还者正在往回退(朝队伍方向走)时, 是否撤销这次限速: 1=撤销(默认, 回退过程按引擎原本的速度上限走, 重新往前跑后立刻恢复限速), 0=旧行为(回退也照样限速).", CVAR_FLAGS);
	// 12v12 1.23.4: 无限尸潮(c1m2 的 onslaught 事件)期间暂时取消跑图限制.
	g_hCvarHordeFree =	CreateConVar("l4d_anti_rush_horde_free",	"1",							"无限尸潮期间是否暂时取消跑图限制: 1=取消(默认, 尸潮期间完全解除限速并停止判定, 尸潮结束后自动恢复), 0=旧行为(尸潮期间照常限速). 只在 l4d_anti_rush_horde_maps 列出的地图上生效.", CVAR_FLAGS);
	g_hCvarHordeMaps =	CreateConVar("l4d_anti_rush_horde_maps",	"c1m2_streets",					"会出无限尸潮的地图名单(逗号分隔的地图名, 如 \"c1m2_streets\"): 只有这些地图在无限尸潮期间才暂停跑图限制. 空 = 全部地图都启用该规则.", CVAR_FLAGS);
	g_hCvarType =		CreateConVar("l4d_anti_rush_type",			"1",							"跑图处罚方式: 1=立即限速到 l4d_anti_rush_slow(默认), 2=传送回队伍. 两种都不影响落后判定.", CVAR_FLAGS);
	g_hCvarWarnLast =	CreateConVar("l4d_anti_rush_warn_last",		"0.0",							"落后预提示距离: 落后超过该值但未达 range_last 时先发聊天提示. 0.0=关闭(默认); 由于 range_last 默认 0.0, 落后判定默认整体关闭, 本项也随之无效.", CVAR_FLAGS);
	g_hCvarWarnLead =	CreateConVar("l4d_anti_rush_warn_lead",		"0.0",							"跑图预提示距离: 领先超过该值但未达 range_lead 时先发聊天提示. 0.0=关闭(默认); 若 range_lead 用默认 1500, 预提示区间不存在, 无提示.", CVAR_FLAGS);
	g_hCvarWarnTime =	CreateConVar("l4d_anti_rush_warn_time",		"10.0",							"聊天提示的最小间隔(秒). 0.0=完全不发提示(同时关闭新增的屏幕/音效/全队提示). 默认 10.0. 注意: 不影响限速/传送是否生效, 检测到即处罚.", CVAR_FLAGS);

	// 12v12 (2026-12-05): 整张图完全不限制跑图的地图名单. 支持完整地图名或前缀(c1m4).
	g_hCvarSkipMaps = CreateConVar("l4d_anti_rush_skip_maps", "c1m4,c2m5,c4m4,c6m3,c7m3,c8m3,c11m5,c14m2",
		"整张地图完全不限制跑图的地图名单(逗号分隔, 支持只写前缀如 c1m4): 命中的地图从进图到换图不判定跑图/不限速/不传送/不发跑图提示. 空=不跳过任何地图.",
		CVAR_FLAGS);

	// 12v12 新增: 拦截时的其他提示输出(不替换原聊天提示).
	g_hCvarHint =		CreateConVar("l4d_anti_rush_hint",			"1",							"拦截时是否显示屏幕中央提示文本(含领先米数/需后退米数/已持续秒数). 0=关闭, 1=开启. 默认 1.", CVAR_FLAGS);
	g_hCvarSound =		CreateConVar("l4d_anti_rush_sound",			"1",							"拦截时是否播放提示音效(ui/beep_error01.wav). 0=关闭, 1=开启. 默认 1.", CVAR_FLAGS);
	g_hCvarNotifyTime =	CreateConVar("l4d_anti_rush_notify_time",	"2.0",							"同一玩家的屏幕提示+音效最小间隔(秒), 防刷屏. 默认 2.0, 最小 1.0.", CVAR_FLAGS, true, 1.0);
	g_hCvarTeamNotify =	CreateConVar("l4d_anti_rush_team_notify",	"1",							"拦截时是否给生还者全队发一条简短聊天提示(只在玩家刚开始被拦时发一次). 0=关闭, 1=开启. 默认 1.", CVAR_FLAGS);
	g_hCvarTeamNotifyTime = CreateConVar("l4d_anti_rush_team_notify_time", "5.0",					"全队简短提示的全局最小间隔(秒), 防止多名玩家同时被拦时刷屏. 默认 5.0, 最小 1.0.", CVAR_FLAGS, true, 1.0);

	// 12v12 新增: AI 生还者(没被玩家接管的 bot)离队伍过远 → 直接传送回队伍. 与前面 rusher/slacker 规则完全独立.
	g_hCvarBotTeleport =	CreateConVar("l4d2_anti_rush_bot_teleport", "1",				"AI 生还者离队自动传送开关: 0=关闭, 1=开启(默认). 这里的 AI 生还者指 team 2 且 IsFakeClient 的身体, 即没被玩家接管的那种.", CVAR_FLAGS);
	g_hCvarBotRange =		CreateConVar("l4d2_anti_rush_bot_range", "1500.0",			"AI 生还者离队传送距离(流距离, Hammer 单位, 1500 约 38 米): 该 AI 生还者与队伍参考点(除它以外全体存活生还者的平均 flow 距离)相差超过该值就传送回队伍, 不分领先还是落后. 0.0=关闭. 默认 1500.0.", CVAR_FLAGS);
	g_hCvarBotInterval =	CreateConVar("l4d2_anti_rush_bot_interval", "1.0",			"AI 生还者离队检测节流(秒): 同一个 AI 生还者最短多久重新检测一次. 检测本身跑在 TimerTest 的 1 秒节拍上, 所以最小 1.0. 默认 1.0.", CVAR_FLAGS, true, 1.0);
	// 12v12 1.23.2 新增: 传送冷却. 注意与上面的 bot_interval 不是一回事 —— bot_interval 只管"多久重新检测一次",
	// 本项管"同一个 bot 最短多久能被真的传送一次"; 冷却期内仍然照常检测, 只是不执行传送.
	// 最小值用 min 参数钳到 30.0(需求: 至少半分钟), 防止管理员误设 0/很小值让冷却失效; 调大不受限制.
	g_hCvarBotCooldown =	CreateConVar("l4d2_anti_rush_bot_teleport_cooldown", "30.0",	"AI 生还者离队传送冷却(秒): 同一个 AI 生还者两次自动传送之间的最短间隔. 最小 30.0(可调大, 不可小于 30.0). 默认 30.0. 注意: 这不同于 l4d2_anti_rush_bot_interval(那只是检测节流).", CVAR_FLAGS, true, BOT_TELEPORT_COOLDOWN_MIN);

	//AutoExecConfig(true, "l4d_anti_rush");

	g_hCvarMPGameMode = FindConVar("mp_gamemode");
	g_hCvarMPGameMode.AddChangeHook(ConVarChanged_Allow);
	g_hCvarModes.AddChangeHook(ConVarChanged_Allow);
	g_hCvarModesOff.AddChangeHook(ConVarChanged_Allow);
	g_hCvarModesTog.AddChangeHook(ConVarChanged_Allow);
	g_hCvarAllow.AddChangeHook(ConVarChanged_Allow);
	g_hCvarFinale.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarFlags.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarIgnore.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarPlayers.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarRangeLast.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarRangeLead.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarTank.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarSlow.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarType.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarWarnLast.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarWarnLead.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarWarnTime.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarHint.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarSound.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarNotifyTime.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarTeamNotify.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarTeamNotifyTime.AddChangeHook(ConVarChanged_Cvars);
	// 12v12 新增: AI 生还者离队传送 cvar 变更钩子
	g_hCvarBotTeleport.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarBotRange.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarBotInterval.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarBotCooldown.AddChangeHook(ConVarChanged_Cvars);

	// 12v12 1.23.4: 无限尸潮暂停跑图判定的 cvar 变更钩子
	g_hCvarHordeFree.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarHordeMaps.AddChangeHook(ConVarChanged_HordeMaps);

	// 12v12 (2026-12-05): 跳过地图名单变更后立刻重算并切换禁用状态.
	g_hCvarSkipMaps.AddChangeHook(ConVarChanged_SkipMaps);

	g_hElevators = new ArrayList();

	// 12v12: 黄血(瘸腿)移动速度, 引擎 cvar, 运行时读取, 避免 cfg 改了 survivor_limp_walk_speed 后限速值不同步.
	g_hCvarLimpSpeed = FindConVar("survivor_limp_walk_speed");
	if (g_hCvarLimpSpeed != null)
		g_hCvarLimpSpeed.AddChangeHook(ConVarChanged_Cvars);

	#if DEBUG_BENCHMARK
	g_Prof = CreateProfiler();
	#endif
}

// ====================================================================================================
//					CVARS
// ====================================================================================================
public void OnConfigsExecuted()
{
	IsAllowed();
}

void ConVarChanged_Allow(Handle convar, const char[] oldValue, const char[] newValue)
{
	IsAllowed();
}

void ConVarChanged_Cvars(Handle convar, const char[] oldValue, const char[] newValue)
{
	GetCvars();
}

// 12v12 1.23.4: 地图名单改了要重算 g_bHordeMap(它按回合缓存, 否则要等下一张图才生效).
void ConVarChanged_HordeMaps(Handle convar, const char[] oldValue, const char[] newValue)
{
	g_hCvarHordeMaps.GetString(g_sHordeMaps, sizeof(g_sHordeMaps));
	UpdateHordeMap();
}

// 12v12 (2026-12-05): 跳过地图名单变更后立刻重算并切换启用状态.
void ConVarChanged_SkipMaps(Handle convar, const char[] oldValue, const char[] newValue)
{
	g_hCvarSkipMaps.GetString(g_sSkipMaps, sizeof(g_sSkipMaps));
	UpdateSkipMap();
	IsAllowed();
}

void GetCvars()
{
	char sTemp[32];
	g_hCvarFlags.GetString(sTemp, sizeof(sTemp));
	g_iCvarFlags = ReadFlagString(sTemp);
	g_iCvarIgnore = g_hCvarIgnore.IntValue;

	g_iCvarFinale = g_hCvarFinale.IntValue;
	g_iCvarPlayers = g_hCvarPlayers.IntValue;
	g_iCvarTank = g_hCvarTank.IntValue;
	g_fCvarSlow = g_hCvarSlow.FloatValue;
	g_iCvarType = g_hCvarType.IntValue;
	g_fCvarRangeLast = g_hCvarRangeLast.FloatValue;
	g_fCvarRangeLead = g_hCvarRangeLead.FloatValue;
	g_fCvarWarnLast = g_hCvarWarnLast.FloatValue;
	g_fCvarWarnLead = g_hCvarWarnLead.FloatValue;
	g_fCvarWarnTime = g_hCvarWarnTime.FloatValue;

	// 12v12 1.23.3: 回退时不限速
	g_iCvarRetreatFree = g_hCvarRetreatFree.IntValue;

	// 12v12 新增提示输出
	g_iCvarHint = g_hCvarHint.IntValue;
	g_iCvarSound = g_hCvarSound.IntValue;
	g_iCvarTeamNotify = g_hCvarTeamNotify.IntValue;
	g_fCvarNotifyTime = g_hCvarNotifyTime.FloatValue;
	g_fCvarTeamNotifyTime = g_hCvarTeamNotifyTime.FloatValue;

	// 12v12 新增: AI 生还者离队传送规则
	g_iCvarBotTeleport = g_hCvarBotTeleport.IntValue;
	g_fCvarBotRange = g_hCvarBotRange.FloatValue;
	g_fCvarBotInterval = g_hCvarBotInterval.FloatValue;
	g_fCvarBotCooldown = g_hCvarBotCooldown.FloatValue;
	// 兜底: 即使有人绕过引擎下限(例如手工改 cfg 后由别处灌进来), 冷却也不允许低于 BOT_TELEPORT_COOLDOWN_MIN.
	if (g_fCvarBotCooldown < BOT_TELEPORT_COOLDOWN_MIN)
		g_fCvarBotCooldown = BOT_TELEPORT_COOLDOWN_MIN;

	// 12v12 1.23.4: 无限尸潮期间暂停跑图判定.
	// 这里只读「开关」和「名单原值」; g_bHordeMap 由 UpdateHordeMap() 按地图重算(不要在每秒的
	// TimerTest 里反复解析名字串). native 是否可用由 OnAllPluginsLoaded 复核, HordePauseActive() 里再判.
	g_iCvarHordeFree = g_hCvarHordeFree.IntValue;
	g_hCvarHordeMaps.GetString(g_sHordeMaps, sizeof(g_sHordeMaps));
	UpdateHordeMap();

	// 12v12 (2026-12-05): 整张图完全不限制跑图的名单.
	g_hCvarSkipMaps.GetString(g_sSkipMaps, sizeof(g_sSkipMaps));
	UpdateSkipMap();

	// 12v12: 限速上限 = 黄血(瘸腿)速度 survivor_limp_walk_speed (引擎默认 85), 运行时同步, 防止 cfg 改过该值后不同步.
	if (g_hCvarLimpSpeed == null)
		g_hCvarLimpSpeed = FindConVar("survivor_limp_walk_speed");

	float fLimp = g_hCvarLimpSpeed != null ? g_hCvarLimpSpeed.FloatValue : LIMP_WALK_SPEED;

	if (fLimp > 0.0 && g_fCvarSlow > fLimp)
		g_fCvarSlow = fLimp;

	if (g_fCvarRangeLast && g_fCvarRangeLast < MINIMUM_RANGE)
		g_fCvarRangeLast = MINIMUM_RANGE;

	if (g_fCvarRangeLead && g_fCvarRangeLead < MINIMUM_RANGE)
		g_fCvarRangeLead = MINIMUM_RANGE;

	if (g_fCvarWarnLast && g_fCvarWarnLast < MINIMUM_RANGE)
		g_fCvarWarnLast = MINIMUM_RANGE;

	if (g_fCvarWarnLead && g_fCvarWarnLead < MINIMUM_RANGE)
		g_fCvarWarnLead = MINIMUM_RANGE;
}

void IsAllowed()
{
	bCvarAllow = g_hCvarAllow.BoolValue;
	bool bAllowMode = IsAllowedGameMode();
	GetCvars();

	// 12v12 (2026-12-05): 命中断图名单时, 与 l4d_anti_rush_allow=0 走同一条禁用路径.
	if (g_bSkipMap)
		bCvarAllow = false;

	if (g_bCvarAllow == false && bCvarAllow == true && bAllowMode == true)
	{
		g_bCvarAllow = true;

		HookEvent("round_start",				Event_RoundStart);
		HookEvent("round_end",					Event_RoundEnd);
		HookEvent("finale_win",					Event_RoundEnd);
		HookEvent("finale_vehicle_leaving",		Event_RoundEnd);
		HookEvent("player_death",				Event_PlayerDeath);
		HookEvent("player_team",				Event_PlayerTeam);

		Event_RoundStart(null, "", false);
	}

	else if (g_bCvarAllow == true && (bCvarAllow == false || bAllowMode == false))
	{
		g_bCvarAllow = false;

		UnhookEvent("round_start",				Event_RoundStart);
		UnhookEvent("round_end",				Event_RoundEnd);
		UnhookEvent("finale_win",				Event_RoundEnd);
		UnhookEvent("finale_vehicle_leaving",	Event_RoundEnd);
		UnhookEvent("player_death",				Event_PlayerDeath);
		UnhookEvent("player_team",				Event_PlayerTeam);

		ResetSlowdown();
		ResetPlugin();
	}
}

int g_iCurrentMode;
public void L4D_OnGameModeChange(int gamemode)
{
	g_iCurrentMode = gamemode;
	if (g_bMapStarted && g_hCvarAllow != null)
		IsAllowed();
}

bool IsAllowedGameMode()
{
	if (g_hCvarMPGameMode == null || !L4D_IsVersusMode())
		return false;

	int iCvarModesTog = g_hCvarModesTog.IntValue;
	if (iCvarModesTog != 0)
	{
		if (g_iCurrentMode == 0)
			g_iCurrentMode = L4D_GetGameModeType();

		if (g_iCurrentMode == 0)
			return false;

		int modeMask = g_iCurrentMode;
		switch (modeMask) // Convert locally; never rewrite the cached Left4DHooks mode.
		{
			case 2:
				modeMask = 4;
			case 4:
				modeMask = 2;
		}

		if (!(iCvarModesTog & modeMask))
			return false;
	}

	char sGameModes[64], sGameMode[64];
	g_hCvarMPGameMode.GetString(sGameMode, sizeof(sGameMode));
	Format(sGameMode, sizeof(sGameMode), ",%s,", sGameMode);

	g_hCvarModes.GetString(sGameModes, sizeof(sGameModes));
	if (sGameModes[0])
	{
		Format(sGameModes, sizeof(sGameModes), ",%s,", sGameModes);
		if (StrContains(sGameModes, sGameMode, false) == -1)
			return false;
	}

	g_hCvarModesOff.GetString(sGameModes, sizeof(sGameModes));
	if (sGameModes[0])
	{
		Format(sGameModes, sizeof(sGameModes), ",%s,", sGameModes);
		if (StrContains(sGameModes, sGameMode, false) != -1)
			return false;
	}

	return true;
}

Action CmdAntiRush(int client, int args)
{
	g_hCvarAllow.BoolValue = !bCvarAllow;
	ReplyToCommand(client, "[防跑图] 功能已%s。", bCvarAllow ? "开启" : "关闭");

	return Plugin_Handled;
}

// ====================================================================================================
//					AI 传送规则的运行期依赖复核 (12v12 新增)
// ====================================================================================================
public void OnAllPluginsLoaded()
{
	// left4dhooks 的部分 native 在 include 里被 MarkNativeAsOptional: 若服务器装的 left4dhooks 比
	// include 更旧, 调用它们在运行期会直接报错(在 TimerTest 里报错会打断整轮检测), 所以这里先复核一遍.
	g_bNtvWarp = NtvAvailable("L4D_WarpToValidPositionIfStuck");

	// 安全屋判定要"开局屋 + 关底屋"两个 native 配合, 缺一个就当作缺失, 整条 AI 传送规则停用.
	g_bNtvCheckpoint = NtvAvailable("L4D_IsInFirstCheckpoint") && NtvAvailable("L4D_IsInLastCheckpoint");

	if (g_hCvarBotTeleport != null && g_hCvarBotTeleport.BoolValue && !g_bNtvCheckpoint)
		LogMessage("[防跑图] 缺少 L4D_IsInFirstCheckpoint / L4D_IsInLastCheckpoint, AI 生还者离队自动传送已停用(无法判定安全屋区域, 以免把安全屋里的 bot 传走). 请升级 left4dhooks.");

	// 12v12 1.23.4: 无限尸潮判定要读 CDirector 的自然尸潮计时器, 这三个 native 在 include 里都是
	// MarkNativeAsOptional —— 服务器装的 left4dhooks 偏旧时调用会直接抛错(而 TimerTest 是每秒跑的,
	// 报错会打断整轮检测), 所以先复核; 缺任何一个就整条规则停用, 只在启动时写一条日志.
	g_bNtvHorde = NtvAvailable("L4D2Direct_GetMobSpawnTimer")
		&& NtvAvailable("CTimer_HasStarted")
		&& NtvAvailable("CTimer_GetRemainingTime");

	if (!g_bNtvHorde && g_iCvarHordeFree != 0)
		LogMessage("[防跑图] 缺少 L4D2Direct_GetMobSpawnTimer / CTimer_HasStarted / CTimer_GetRemainingTime, 「无限尸潮期间暂停跑图限制」已停用. 请升级 left4dhooks.");

	// native 复核完之后再算一次名单(GetCvars() 早于这里执行, 那时 g_bNtvHorde 还是 false).
	UpdateHordeMap();
	UpdateSkipMap();
}

// native 是否真的绑定: include 里 MarkNativeAsOptional 的符号必须这样在运行期复核, 不能指望编译期.
stock bool NtvAvailable(const char[] name)
{
	return GetFeatureStatus(FeatureType_Native, name) == FeatureStatus_Available;
}

// ====================================================================================================
//					无限尸潮期间暂停跑图判定 (12v12 1.23.4 新增)
// ====================================================================================================
// 需求: c1m2 开启无限尸潮事件时, 暂时取消跑图限制; 没有无限尸潮事件时, 正常限制跑图.
//
// 判据照抄本仓库已长期在用的 l4d2_horde_equaliser.sp:189 / l4d2_horde.sp:146 的 IsInfiniteHordeActive():
//   取 CDirector 的自然尸潮 CountdownTimer(L4D2Direct_GetMobSpawnTimer),
//   已启动(CTimer_HasStarted) 且剩余秒数 <= 10 即视为「正在刷尸潮」.
// 为什么这条判据能跟着 onslaught 事件走:
//   · 事件脚本(c1_gunshop_onslaught_rework.nut 的 MobSpawnMinTime/MobSpawnMaxTime = 3/4)每刷一波都会
//     Director.ResetMobTimer() 把计时器重置到几秒 —— 整个事件期间剩余时间始终压在 10 秒以内;
//   · 事件结束后脚本不再重置, 计时器回到 z_mob_spawn_{min,max}_interval_normal(本模式 confogl.cfg 里是
//     3600 秒), 剩余时间立刻远大于 10, 判据自动为假, 不需要任何"事件结束"事件来收尾.
// 边界:
//   · 计时器没启动(CTimer_Null / 未运行) => CTimer_HasStarted 为假 => 不算尸潮, 正常限速;
//   · z_mob_spawn_*_interval_normal 设得比 10 秒还小的服: 此时自然尸潮本身就已经"无限"了, 判据仍然正确;
//   · 同理 boomer 胆汁 / 警报车触发的尸潮也会重置这个计时器 —— 那些时候同样不该拦跑图的人(他们本来
//     就该顶上去打), 行为上是可接受的.
bool IsInfiniteHordeActive()
{
	CountdownTimer timer = L4D2Direct_GetMobSpawnTimer();

	// L4D2Direct_GetMobSpawnTimer 查不到时返回 CTimer_Null(0); 先判空再交给 CTimer_*(include 没写
	// 对 CTimer_Null 的处理方式, 这里不赌 native 的容错行为).
	if (timer == CTimer_Null || !CTimer_HasStarted(timer))
		return false;

	return CTimer_GetRemainingTime(timer) <= float(HORDE_FREE_COUNTDOWN);
}

// 此刻要不要「暂停跑图判定」: 规则启用 + 本图在白名单里 + 当前确实是无限尸潮.
// 与「坦克在场暂停」并列使用, 走的是同一条撤限速路径(见 TimerTest).
bool HordePauseActive()
{
	if (g_iCvarHordeFree == 0 || !g_bNtvHorde || !g_bHordeMap)
		return false;

	// 判据为真: 记下宽限截止时刻, 立刻暂停.
	// 判据刚变假(两波尸潮之间的空档 / 计时器一瞬间被 invalidate): 宽限期内仍然暂停,
	// 避免「暂停 -> 限速 -> 暂停」这种每秒钟闪一次的抖动, 玩家的速度上限也会跟着抖.
	// 宽限期过后就彻底恢复原来的判定 —— 需求里的「没有无限尸潮事件时正常限制跑图」.
	float fNow = GetGameTime();

	if (IsInfiniteHordeActive())
	{
		g_fHordeHoldUntil = fNow + HORDE_FREE_HOLD;
		return true;
	}

	return fNow < g_fHordeHoldUntil;
}

// 按当前地图重算 g_bHordeMap. 名字串只在换图 / cvar 变更时解析, 不在每秒的 TimerTest 里做.
// 名单为空 = 全部地图都启用该规则(与其它"空 = 不限制"的 cvar 语义保持一致).
void UpdateHordeMap()
{
	g_bHordeMap = false;

	// 名单是空串: 所有地图都算命中.
	char sList[HORDE_MAPS_LEN];
	strcopy(sList, sizeof(sList), g_sHordeMaps);
	TrimString(sList);

	if (sList[0] == '\0')
	{
		g_bHordeMap = true;
		return;
	}

	// 地图名还没取到(理论上 round_start / OnMapStart 已经填过)就先不算命中, 下一回合会重算.
	if (g_sMap[0] == '\0')
		return;

	char aMaps[16][64];
	int iCount = ExplodeString(sList, ",", aMaps, sizeof(aMaps), sizeof(aMaps[]));

	for (int i = 0; i < iCount; i++)
	{
		TrimString(aMaps[i]);
		if (aMaps[i][0] == '\0')
			continue;

		// 完整地图名(c1m2_streets)直接命中; 也接受只写前缀(c1m2)的写法 —— 只在后缀是
		// "_" 分隔时才算, 免得 "c1m2" 误配到 "c1m20_xxx" 这种不存在的歧义写法.
		int iLen = strlen(aMaps[i]);
		int iMapLen = strlen(g_sMap);

		if (strcmp(aMaps[i], g_sMap, false) == 0
			|| (iLen < iMapLen && strncmp(aMaps[i], g_sMap, iLen, false) == 0 && g_sMap[iLen] == '_'))
		{
			g_bHordeMap = true;
			return;
		}
	}
}

// 12v12 (2026-12-05): 按当前地图重算 g_bSkipMap(整张图完全不限制跑图的名单).
// 名单为空 = 不跳过任何地图. 匹配规则与 UpdateHordeMap 一致: 完整地图名, 或前缀 + "_" 边界.
void UpdateSkipMap()
{
	g_bSkipMap = false;

	char sList[SKIP_MAPS_LEN];
	strcopy(sList, sizeof(sList), g_sSkipMaps);
	TrimString(sList);

	if (sList[0] == '\0' || g_sMap[0] == '\0')
		return;

	char aMaps[16][64];
	int iCount = ExplodeString(sList, ",", aMaps, sizeof(aMaps), sizeof(aMaps[]));

	for (int i = 0; i < iCount; i++)
	{
		TrimString(aMaps[i]);
		if (aMaps[i][0] == '\0')
			continue;

		int iLen = strlen(aMaps[i]);
		int iMapLen = strlen(g_sMap);

		if (strcmp(aMaps[i], g_sMap, false) == 0
			|| (iLen < iMapLen && strncmp(aMaps[i], g_sMap, iLen, false) == 0 && g_sMap[iLen] == '_'))
		{
			g_bSkipMap = true;
			return;
		}
	}
}

// ====================================================================================================
//					HOOK CUSTOM ARLARM EVENTS
// ====================================================================================================
int g_iSectionLevel;

void LoadEventConfig()
{
	g_bFoundMap = false;

	char sPath[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, sPath, sizeof(sPath), EVENTS_CONFIG);

	if (FileExists(sPath))
		ParseConfigFile(sPath);
}

bool ParseConfigFile(const char[] file)
{
	SMCParser parser = new SMCParser();
	SMC_SetReaders(parser, ColorConfig_NewSection, ColorConfig_KeyValue, ColorConfig_EndSection);
	parser.OnEnd = ColorConfig_End;

	char error[128];
	int line = 0, col = 0;
	SMCError result = parser.ParseFile(file, line, col);

	if (result != SMCError_Okay)
	{
		parser.GetErrorString(result, error, sizeof(error));
		SetFailState("%s on line %d, col %d of %s [%d]", error, line, col, file, result);
	}

	delete parser;
	return (result == SMCError_Okay);
}

SMCResult ColorConfig_NewSection(Handle parser, const char[] section, bool quotes)
{
	g_iSectionLevel++;

	// Map
	if (g_iSectionLevel == 2 && strcmp(section, g_sMap) == 0)
		g_bFoundMap = true;
	else
		g_bFoundMap = false;

	return SMCParse_Continue;
}

SMCResult ColorConfig_KeyValue(Handle parser, const char[] key, const char[] value, bool key_quotes, bool value_quotes)
{
	// On / Off
	if (g_iSectionLevel == 2 && g_bFoundMap)
	{
		if (strcmp(key, "add") == 0)
			g_fEventExtended = StringToFloat(value);
		else
		{
			static char sSplit[3][64];

			int len = ExplodeString(value, ":", sSplit, sizeof(sSplit), sizeof(sSplit[]));
			if (len != 3)
				LogError("Malformed string in l4d_anti_rush.cfg. Section [%s] key [%s] value [%s].", g_sMap, key, value);
			else
			{
				int entity = FindByClassTargetName(sSplit[0], sSplit[1]);
				if (entity != INVALID_ENT_REFERENCE)
				{
					if (strcmp(key, "1") == 0)
						HookSingleEntityOutput(entity, sSplit[2], OutputStart);
					else if (strcmp(key, "0") == 0)
						HookSingleEntityOutput(entity, sSplit[2], OutputStop);
				}
			}
		}
	}

	return SMCParse_Continue;
}

void OutputStart(const char[] output, int caller, int activator, float delay)
{
	g_bEventStarted = true;
}

void OutputStop(const char[] output, int caller, int activator, float delay)
{
	g_bEventStarted = false;
}


SMCResult ColorConfig_EndSection(Handle parser)
{
	g_iSectionLevel--;
	return SMCParse_Continue;
}

void ColorConfig_End(Handle parser, bool halted, bool failed)
{
	if (failed)
		SetFailState("Error: Cannot load the config file: \"%s\"", EVENTS_CONFIG);
}

int FindByClassTargetName(const char[] sClass, const char[] sTarget)
{
	char sName[64];
	int entity = INVALID_ENT_REFERENCE;

	// Is targetname numeric?
	bool numeric = true;
	for (int i = 0; i < strlen(sTarget); i++)
	{
		if (IsCharNumeric(sTarget[i]) == false)
		{
			numeric = false;
			break;
		}
	}

	// Search by hammer ID or targetname
	while ((entity = FindEntityByClassname(entity, sClass)) != INVALID_ENT_REFERENCE)
	{
		if (numeric)
		{
			if (GetEntProp(entity, Prop_Data, "m_iHammerID") == StringToInt(sTarget))
				return entity;
		}
		else
		{
			GetEntPropString(entity, Prop_Data, "m_iName", sName, sizeof(sName));
			if (strcmp(sTarget, sName) == 0)
				return entity;
		}
	}

	return INVALID_ENT_REFERENCE;
}

// ====================================================================================================
//					EVENTS
// ====================================================================================================
void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	ResetPlugin();
	GetCurrentMap(g_sMap, sizeof(g_sMap));
	// 12v12 1.23.4: 回合开始时再算一次(OnMapStart 之后 cfg 可能又改过 l4d_anti_rush_horde_maps).
	UpdateHordeMap();
	// 12v12 (2026-12-05): 回合开始时再算一次跳过名单(换图后 cfg 可能又改过 l4d_anti_rush_skip_maps).
	UpdateSkipMap();

	// Finales allowed, or not finale
	if (g_iCvarFinale || (g_iCvarFinale == 0 && L4D_IsMissionFinalMap() == false))
	{
		// Gauntlet finale only
		if (g_iCvarFinale == 2 && g_bLeft4Dead2)
		{
			int entity = FindEntityByClassname(-1, "trigger_finale");
			if (entity != -1)
			{
				if (GetEntProp(entity, Prop_Data, "m_type") != 1)
					return;
			}
		}

		g_hTimer = CreateTimer(1.0, TimerTest, _, TIMER_REPEAT);

		LoadEventConfig();
	}

	// Get elevators
	// .Clear() is creating a memory leak
	// g_hElevators.Clear();
	delete g_hElevators;
	g_hElevators = new ArrayList();

	int entity = -1;
	while ((entity = FindEntityByClassname(entity, "func_elevator")) != INVALID_ENT_REFERENCE)
	{
		g_hElevators.Push(EntIndexToEntRef(entity));
	}
}

void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
	ResetSlowdown();
	ResetPlugin();
}

void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));

	if (client)
		ResetClient(client);
}

void Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));

	if (client)
		ResetClient(client);
}

public void OnMapStart()
{
	GetCurrentMap(g_sMap, sizeof(g_sMap));
	g_bMapStarted = true;

	// 12v12 1.23.4: 换图后立刻按新地图重算「无限尸潮白名单」, 免得沿用上一张图的 g_bHordeMap.
	UpdateHordeMap();
	// 12v12 (2026-12-05): 换图后重算「整张图不限制跑图」名单.
	UpdateSkipMap();

	// 12v12: 拦截提示音需要换图后重新预缓存, 否则 EmitSoundToClient 无声.
	PrecacheSound(SOUND_INTERCEPT, true);
}

public void OnMapEnd()
{
	g_bMapStarted = false;
	ResetPlugin();
}

public void OnClientDisconnect(int client)
{
	ResetClient(client);
}

public void OnPluginEnd()
{
	ResetSlowdown();
}

void ResetPlugin()
{
	for (int i = 1; i <= MAXPLAYERS; i++)
	{
		ResetClient(i);
	}

	delete g_hTimer;

	// .Clear() is creating a memory leak
	// g_hElevators.Clear();
	delete g_hElevators;
	g_hElevators = new ArrayList();

	g_fEventExtended = 0.0;
	g_bEventStarted = false;
	g_fTeamNotifyTime = 0.0;
	// 12v12 1.23.4: 尸潮宽限也按回合重置, 免得上一回合遗留的截止时刻把新回合开场也判成"尸潮中".
	g_fHordeHoldUntil = 0.0;
	// 12v12 新增: AI 传送提示同样按回合重置, 免得上回合的计时拖到本回合(g_fBotNextCheck 由上面的 ResetClient 清).
	g_fBotNotifyTime = 0.0;
}

// keepBotTeleportCooldown: 只有"新回合 / 新一条命 / 换边 / 断线"这类真正的状态重置才清传送冷却;
// TimerTest 里"本 tick 不再跑图 → 撤限速"那次调用必须传 true, 否则领先的 bot 刚被传送、下一 tick 限速一解除
// 冷却就被清空, 又退回"每秒可传送一次". 默认 false, 其余调用点语义不变.
void ResetClient(int i, bool keepBotTeleportCooldown = false)
{
	if (g_bInhibit[i] && i <= MaxClients && IsClientInGame(i))
		SDKUnhook(i, SDKHook_PreThinkPost, PreThinkPost);

	g_bInhibit[i] = false;
	g_fExecute[i] = 0.0;
	// 12v12 新增: 客户端状态被整体重置时, 一并清掉 AI 传送检测的节流时间, 免得上一条命的计时拖累新状态.
	g_fBotNextCheck[i] = 0.0;
	// 12v12 1.23.2: 传送冷却同样要清 —— 新回合/新一条命第一次离队应立即允许传送, 不该被上一回合的冷却挡住.
	// 但"撤限速"不算新状态, 那种调用保留冷却(见上面的参数说明).
	if (!keepBotTeleportCooldown)
		g_fBotNextTeleport[i] = 0.0;
	g_fHintWarn[i] = 0.0;
	// 12v12 1.23.3: 回退跟踪状态一并清掉(断线/换边/死亡/新回合/本次不再跑图都走这里).
	ClearRetreatState(i);
	ResetNotifyState(i);
}

// 12v12: 清掉新增提示输出的状态(断线/换边/死亡/回合结束/本次未再跑图时调用).
void ResetNotifyState(int i)
{
	g_fNotify[i] = 0.0;
	g_fRushSince[i] = 0.0;
	g_bRushState[i] = false;
	g_bNotified[i] = false;
	g_bIntercepted[i] = false;
}

void ResetNotifyStates()
{
	for (int i = 1; i <= MAXPLAYERS; i++)
	{
		ResetNotifyState(i);
	}
}

void ResetSlowdown()
{
	for (int i = 1; i <= MaxClients; i++)
	{
		if (g_bInhibit[i] && IsClientInGame(i))
		{
			SDKUnhook(i, SDKHook_PreThinkPost, PreThinkPost);
		}

		g_bInhibit[i] = false;
	}
}

bool FlowJudgment()
{
	static int client;
	static float flow;
	flow = (client = L4D_GetHighestFlowSurvivor()) != -1 ? L4D2Direct_GetFlowDistance(client) : L4D2_GetFurthestSurvivorFlow();
	if (L4D2Direct_GetMapMaxFlowDistance() > 0.0 && flow > 0.0)
		return true;

	return false;
}

// ====================================================================================================
//					LOGIC
// ====================================================================================================
// Keep every living body in the distance sample. Temporary inability to move
// affects punishment only, never the team's reference distance.
bool CanPunishSurvivor(int client)
{
	if (!IsClientInGame(client) || GetClientTeam(client) != 2 || !IsPlayerAlive(client)
		|| !SurvivorsState(client) || SurvivorsUnderControl(client))
		return false;
	if (GetEntPropEnt(client, Prop_Send, "m_useActionTarget") > 0
		|| GetEntPropEnt(client, Prop_Send, "m_reviveOwner") > 0
		|| GetEntPropEnt(client, Prop_Send, "m_reviveTarget") > 0)
		return false;
	int ground = GetEntPropEnt(client, Prop_Send, "m_hGroundEntity");
	return ground <= MaxClients || g_hElevators.FindValue(EntIndexToEntRef(ground)) == -1;
}

Action TimerTest(Handle timer)
{
	// 12v12 (2026-12-05): 名单内地图整张图完全不限制跑图 —— 撤掉所有限制后直接返回
	// (正常情况下 IsAllowed 已经把 timer 删掉, 这里只是 cvar 热重载等边角情况下的兜底).
	if (g_bSkipMap)
	{
		ResetSlowdown();
		ResetNotifyStates();
		return Plugin_Continue;
	}

	// 12v12 1.23.4: 第二条暂停理由 —— 无限尸潮期间(判据见 HordePauseActive 的注释).
	// 这里只停「跑图判定/限速/传送」这一路: 先把已有的限速全部撤掉, 再让采样与 AI 传送照常跑.
	// (AI 生还者离队自动传送不是"限制", 尸潮里更需要它把落后的 bot 拉回队伍, 所以不跟着停.)
	bool bHordePause = g_bMapStarted && HordePauseActive();

	if (bHordePause)
	{
		ResetSlowdown();

		// 尸潮可能持续几分钟, 期间没人更新回退跟踪的采样(UpdateRetreatState 只在跑图判定里调用).
		// 不清理的话, 尸潮结束后第一拍会拿"几分钟前的 flow"算 dt/峰值, 容易误判成正在回退而白送速度.
		for (int i = 1; i <= MaxClients; i++)
			ClearRetreatState(i);
	}

	if (!g_bMapStarted || !FlowJudgment() || (g_iCvarTank == 0 && L4D2_GetTankCount() > 0))
	{
		ResetSlowdown();
		ResetNotifyStates();	// 12v12: 暂停判定期间清掉新增提示状态, 恢复后重新计时.
		return Plugin_Continue;
	}

	#if DEBUG_BENCHMARK
	StartProfiling(g_Prof);
	#endif

	int clients[MAXPLAYERS + 1], count;
	float flows[MAXPLAYERS + 1], totalFlow;
	bool punishable[MAXPLAYERS + 1], rushing[MAXPLAYERS + 1];
	for (int client = 1; client <= MaxClients; client++)
	{
		if (!IsClientInGame(client) || GetClientTeam(client) != 2 || !IsPlayerAlive(client))
			continue;
		bool immune = g_iCvarFlags != 0 && CheckCommandAccess(client, "", g_iCvarFlags, true);
		if (immune && g_iCvarIgnore == 0)
			continue;
		float flow = L4D2Direct_GetFlowDistance(client);
		if (flow < 0.0) // Zero is a valid start-of-map sample.
			continue;
		clients[count] = client;
		flows[count++] = flow;
		totalFlow += flow;
		punishable[client] = !immune && CanPunishSurvivor(client);
	}

	// 12v12 新增: AI 生还者(没被玩家接管)离队伍过远 → 直接传送回队伍.
	// 放在这里是为了复用上面已经算好的一份采样(clients/flows/count/totalFlow), 不再单独扫一遍 flow;
	// 它独立于下面的 count >= g_iCvarPlayers 门槛(只要求 count >= 2, 即至少有 1 个队友), 也独立于 l4d_anti_rush_type.
	CheckBotsTeleport(clients, flows, count, totalFlow);

	// 12v12 1.23.4: 尸潮期间整段跳过跑图判定 —— 不做 lead/behind 计算, 不挂 PreThinkPost,
	// 不发任何"跑图/传送"提示, 也自然不会有新的限速. 走到 else 分支只需清提示状态;
	// 上面那次 ResetSlowdown 已经把手上的限速解除干净, 所以尸潮结束(下一 tick)一恢复就是干净的判定状态.
	if (!bHordePause && count >= g_iCvarPlayers)
	{
		float averageFlow = totalFlow / float(count);
		float extension = g_bEventStarted ? g_fEventExtended : 0.0;
		float now = GetGameTime();
		for (int i = 0; i < count; i++)
		{
			int client = clients[i];
			if (!punishable[client])
				continue;
			float lead = flows[i] - averageFlow - extension;
			float behind = averageFlow - flows[i] - extension;
			if (g_fCvarRangeLead > 0.0 && lead > g_fCvarRangeLead)
			{
				if (g_iCvarType == 1)
				{
					rushing[client] = true;
					if (!g_bInhibit[client])
					{
						g_bInhibit[client] = true;
						SDKHook(client, SDKHook_PreThinkPost, PreThinkPost);
					}

					// 12v12 1.23.3: 先更新「他是不是在往回退」, PreThinkPost 据此决定这一 tick 要不要限速.
					UpdateRetreatState(client, flows[i], now);
					PreThinkPost(client);
					if (g_fCvarWarnTime > 0.0 && g_fExecute[client] < now)
					{
						g_fExecute[client] = now + g_fCvarWarnTime;
						PrintToChat(client, "\x04[提示]\x05你领先队伍平均位置太远，已限速，请回退队伍。");
					}
					// 12v12: 限速时的其他提示输出(屏幕文本/音效/全队简短提示), 不替换上面的聊天提示.
					NotifyIntercept(client, lead, 1, now);
				}
				else if (g_iCvarType == 2)
				{
					// Choose a mobile, unpinned teammate near the mean; never teleport to a hanging body.
					int target;
					float nearest = 999999.0;
					for (int x = 0; x < count; x++)
					{
						float delta = FloatAbs(flows[x] - averageFlow);
						if (clients[x] != client && flows[x] < flows[i] && delta < nearest
							&& CanPunishSurvivor(clients[x]))
						{
							target = clients[x];
							nearest = delta;
						}
					}
					if (target > 0)
					{
						float pos[3];
						GetClientAbsOrigin(target, pos);
						SetEntProp(client, Prop_Send, "m_bDucked", 1);
						SetEntityFlags(client, GetEntityFlags(client) | FL_DUCKING);
						TeleportEntity(client, pos, NULL_VECTOR, NULL_VECTOR);
						if (g_fCvarWarnTime > 0.0 && g_fExecute[client] < now)
						{
							g_fExecute[client] = now + g_fCvarWarnTime;
							PrintToChat(client, "\x04[提示]\x05你领先队伍太远，已传送回队伍。");
						}
						// 12v12: 传送时的其他提示输出(屏幕文本/音效/全队简短提示).
						NotifyIntercept(client, lead, 2, now);
					}
				}
			}
			else if (g_fCvarWarnTime > 0.0 && g_fCvarRangeLead > 0.0 && g_fCvarWarnLead > 0.0
				&& lead > g_fCvarWarnLead && g_fHintWarn[client] < now)
			{
				g_fHintWarn[client] = now + g_fCvarWarnTime;
				PrintToChat(client, "\x04[提示]\x05你领先队伍太远，请回退队伍。");
			}
			if (g_fCvarWarnTime > 0.0 && g_fCvarRangeLast > 0.0
				&& (behind > g_fCvarRangeLast || (g_fCvarWarnLast > 0.0 && behind > g_fCvarWarnLast))
				&& g_fExecute[client] < now)
			{
				g_fExecute[client] = now + g_fCvarWarnTime;
				PrintToChat(client, "\x04[提示]\x05你落后队伍太远，请尽快跟上队伍。");
			}
		}
	}
	else
	{
		// 12v12: 有效人数不足, 本 tick 没有任何拦截 → 清掉新增提示状态, 避免下次拦截时"已持续秒数"从旧值继续累加.
		ResetNotifyStates();
	}
	for (int client = 1; client <= MaxClients; client++)
	{
		if (g_bInhibit[client] && !rushing[client])
			ResetClient(client, true);	// 12v12 1.23.2: 只是撤限速, 保留 AI 传送冷却(见 ResetClient 的参数说明)

		// 12v12: 本 tick 没被判为跑图 → 清掉提示状态, 让下次被拦时重新计时并重新发全队提示.
		if (!g_bIntercepted[client])
			ResetNotifyState(client);

		g_bIntercepted[client] = false;
	}

	#if DEBUG_BENCHMARK
	StopProfiling(g_Prof);
	float speed = GetProfilerTime(g_Prof);
	if (speed < g_fBenchMin) g_fBenchMin = speed;
	if (speed > g_fBenchMax) g_fBenchMax = speed;
	g_fBenchAvg += speed;
	g_iBenchTicks++;
	PrintToServer("Anti Rush benchmark: %f (Min %f. Avg %f. Max %f)", speed, g_fBenchMin, g_fBenchAvg / g_iBenchTicks, g_fBenchMax);
	#endif
	return Plugin_Continue;
}

void PreThinkPost(int client)
{
	if (!CanPunishSurvivor(client))
	{
		ResetClient(client);
		return;
	}

	// 12v12 1.23.3: 已确认他在往回退 → 这一 tick 完全不施加限速.
	// 只在刚进入回退状态时把引擎原值写回去一次, 之后完全交给引擎:
	// 引擎每个 tick 都会按当前状态(健康/瘸腿/水中/...)重算 m_flMaxspeed,
	// 我们不插这一脚, 也就不会覆盖掉引擎或其它插件设的更低速度.
	if (g_bRetreat[client])
	{
		if (!g_bSpeedRestored[client])
		{
			g_bSpeedRestored[client] = true;
			RestoreMaxSpeed(client);
		}

		return;
	}

	g_bSpeedRestored[client] = false;

	// A cap must not raise an engine/other-plugin speed that is already lower.
	float fMaxSpeed = GetEntPropFloat(client, Prop_Send, "m_flMaxspeed");

	if (fMaxSpeed > g_fCvarSlow)
	{
		// 每次压上限之前先记下引擎自己给的值: 回退撤限速时按这个原值写回, 不硬编码 250/300.
		// 引擎每 tick 都会重算这个属性, 所以这里记到的永远是「他此刻本该有的上限」.
		g_fSpeedBase[client] = fMaxSpeed;
		SetEntPropFloat(client, Prop_Send, "m_flMaxspeed", g_fCvarSlow);
	}
}

/**
 * 12v12 1.23.3: 把速度上限写回「施加限速之前引擎自己的那个值」.
 * 必须用记录值, 不能写死 250/300 —— 生还者的正常上限本来就不是常量
 * (瘸腿 85 / 水中 / 梯子 / 其它插件改过), 写死一个值会留下永久加速(或永久减速)的 buff.
 * 当前值已经不低于原值时什么都不做, 绝不主动抬速.
 */
void RestoreMaxSpeed(int client)
{
	float fBase = g_fSpeedBase[client];

	if (fBase <= 0.0)
		return;		// 没记到原值(限速其实从未生效过) → 保持引擎当前值, 不猜

	if (GetEntPropFloat(client, Prop_Send, "m_flMaxspeed") < fBase)
		SetEntPropFloat(client, Prop_Send, "m_flMaxspeed", fBase);
}

/**
 * 12v12 1.23.3: 清掉某个玩家的「回退」跟踪状态(断线 / 换边 / 死亡 / 新回合 / 本次不再跑图).
 */
void ClearRetreatState(int client)
{
	g_fSpeedBase[client] = 0.0;
	g_fFlowPeak[client] = 0.0;
	g_fFlowLast[client] = 0.0;
	g_fFlowAt[client] = 0.0;
	g_fRetreatHold[client] = 0.0;
	g_fForwardHold[client] = 0.0;
	g_bRetreat[client] = false;
	g_bSpeedRestored[client] = false;
}

/**
 * 12v12 1.23.3: 更新「这个被限速的玩家是不是在往回退」.
 * 只在 TimerTest 判定 type=1(限速) 的分支里调用, 每个 flow 采样点一次(节拍 1.0 秒).
 *
 * 判据(两条同时成立才算这一拍「在回退」):
 *   ① 和上一拍比 flow 在变小(方向是朝队伍那边);
 *   ② 相对本次限速期间的 flow 峰值已经往回走了至少 RETREAT_DROP_MIN.
 * 连续满足 RETREAT_HOLD_MIN 秒才真正撤限速; 撤了之后再连续 RETREAT_FORWARD_MIN 秒
 * 观察到「flow 在变大」就恢复限速 —— 易出难进, 不会给跑图的人白送一段路.
 *
 * 为什么不用视角/速度向量: 被 Smoker 拖、被 Charger 撞、被 Tank 打飞时瞬时速度和朝向都会乱,
 * 那是「被别人推动」而不是「自己在往回走」; 而 flow 距离只反映他在关卡里的真实推进方向,
 * 加上「必须连续两拍 + 相对峰值后退一段距离」的滞回, 一次性位移不会被误判.
 * (另外这些被控状态本来就被 CanPunishSurvivor 挡掉了, 根本走不到这里.)
 */
void UpdateRetreatState(int client, float flow, float now)
{
	// 开关关闭 = 旧行为(回退也照样限速), 顺手把状态清干净, 切 cvar 不留残影.
	if (!g_iCvarRetreatFree)
	{
		ClearRetreatState(client);
		return;
	}

	// 第一次采样(或状态刚被清过): 只建立基准, 不做判定.
	if (g_fFlowAt[client] <= 0.0)
	{
		g_fFlowPeak[client] = flow;
		g_fFlowLast[client] = flow;
		g_fFlowAt[client] = now;
		return;
	}

	float dt = now - g_fFlowAt[client];

	if (dt < 0.0)
		dt = 0.0;

	float fPrev = g_fFlowLast[client];

	g_fFlowLast[client] = flow;
	g_fFlowAt[client] = now;

	if (flow > g_fFlowPeak[client])
		g_fFlowPeak[client] = flow;

	bool bBacking = (flow < fPrev) && (flow <= g_fFlowPeak[client] - RETREAT_DROP_MIN);
	bool bAdvancing = (flow > fPrev);

	if (g_bRetreat[client])
	{
		// 已在回退状态: 只看「是不是重新往前跑了」, 别的都不改.
		if (bAdvancing)
		{
			g_fForwardHold[client] += dt;

			if (g_fForwardHold[client] >= RETREAT_FORWARD_MIN)
			{
				g_bRetreat[client] = false;
				g_fForwardHold[client] = 0.0;
				g_fRetreatHold[client] = 0.0;
				g_fFlowPeak[client] = flow;	// 以当前位置为新的峰值基准
			}
		}
		else
		{
			g_fForwardHold[client] = 0.0;
		}

		return;
	}

	// 还没进入回退: 累计「连续在往回退」的时长, 中间只要有一拍不是回退就清零重来.
	if (bBacking)
		g_fRetreatHold[client] += dt;
	else
		g_fRetreatHold[client] = 0.0;

	if (g_fRetreatHold[client] >= RETREAT_HOLD_MIN)
	{
		g_bRetreat[client] = true;
		g_bSpeedRestored[client] = false;
		g_fForwardHold[client] = 0.0;
	}
}

// ====================================================================================================
//					拦截时的其他提示输出 (12v12 新增)
// ====================================================================================================
// 调用时机: TimerTest 判定某人跑图并已执行限速(type=1)或传送(type=2)之后.
// 输出三类与原聊天提示并存的提示: 本人屏幕提示文本 + 本人音效 + 生还者全队简短聊天.
// 节流: 同一玩家 notify_time 秒一次; 全队提示只在"刚开始被拦"时发一次, 且全局 team_notify_time 秒一条.
void NotifyIntercept(int client, float lead, int type, float now)
{
	// warn_time = 0 表示"完全不发提示", 新增提示也一并静默(与原有聊天提示保持同一总开关).
	if (g_fCvarWarnTime <= 0.0)
		return;

	// 状态变化: 从"未被拦"变成"被拦" → 记录起点, 并把全队提示重新置为可发.
	if (!g_bRushState[client])
	{
		g_bRushState[client] = true;
		g_fRushSince[client] = now;
		g_bNotified[client] = false;
	}

	// ---- 本人提示: 屏幕中央文本 + 音效, 受 notify_time 节流 ----
	if ((g_iCvarHint || g_iCvarSound) && now >= g_fNotify[client])
	{
		g_fNotify[client] = now + g_fCvarNotifyTime;

		if (g_iCvarHint)
		{
			// flow 距离单位是 Hammer 单位, 乘 0.0254 换算成米, 玩家才看得懂.
			int meters = RoundToNearest(lead * METERS_PER_UNIT);
			int elapsed = RoundToNearest(now - g_fRushSince[client]);

			if (type == 1)
			{
				// 还需后退多少米才算回到阈值内(至少 1 米, 避免显示 0).
				int need = RoundToNearest((lead - g_fCvarRangeLead) * METERS_PER_UNIT);
				if (need < 1)
					need = 1;

				// 12v12 1.23.3: 回退期间限速已经撤掉, 提示要如实说明, 否则玩家会以为还被卡着.
				if (g_bRetreat[client])
					PrintHintText(client, "限速已暂停(正在回退)\n领先队伍约 %d 米, 已持续 %d 秒\n请继续后退约 %d 米等待队友", meters, elapsed, need);
				else
					PrintHintText(client, "已被限速\n领先队伍约 %d 米, 已持续 %d 秒\n请后退约 %d 米等待队友", meters, elapsed, need);
			}
			else
			{
				PrintHintText(client, "已被传送回队伍\n领先队伍约 %d 米\n请与队友同行");
			}
		}

		if (g_iCvarSound)
			EmitSoundToClient(client, SOUND_INTERCEPT);
	}

	// ---- 全队简短提示: 仅状态变化时发一次, 且受全局间隔限制 ----
	if (g_iCvarTeamNotify && !g_bNotified[client] && now >= g_fTeamNotifyTime)
	{
		g_bNotified[client] = true;
		g_fTeamNotifyTime = now + g_fCvarTeamNotifyTime;

		char sName[MAX_NAME_LENGTH], sAction[32];
		GetClientName(client, sName, sizeof(sName));

		if (type == 1)
			strcopy(sAction, sizeof(sAction), "限速");
		else
			strcopy(sAction, sizeof(sAction), "传送回队伍");

		for (int i = 1; i <= MaxClients; i++)
		{
			// 只发生还者队伍(含被拦者本人), bot 不发; 避免全服广播刷屏.
			if (IsClientInGame(i) && !IsFakeClient(i) && GetClientTeam(i) == 2)
				PrintToChat(i, "\x04[防跑图]\x05%s 领先队伍太远，已被%s。", sName, sAction);
		}
	}

	g_bIntercepted[client] = true;
}

bool SurvivorsState(int client)
{
	return !GetEntProp(client, Prop_Send, "m_isIncapacitated") && !GetEntProp(client, Prop_Send, "m_isHangingFromLedge");
}

bool SurvivorsUnderControl(int client)
{
	if (GetEntPropEnt(client, Prop_Send, "m_tongueOwner") > 0)
		return true;

	if (GetEntPropEnt(client, Prop_Send, "m_pounceAttacker") > 0)
		return true;

	if (GetEntPropEnt(client, Prop_Send, "m_jockeyAttacker") > 0)
		return true;

	if (GetEntPropEnt(client, Prop_Send, "m_carryAttacker") > 0 || GetEntPropEnt(client, Prop_Send, "m_pummelAttacker") > 0)
		return true;

	return false;
}

// ====================================================================================================
//					AI 生还者离队自动传送 (12v12 新增)
// ====================================================================================================
// 需求: 没被玩家接管的 AI 生还者(team 2 且 IsFakeClient)离队伍太远时, 直接传送回队伍 —— 不先限速、不等警告.
// 与原有 rusher/slacker 逻辑完全独立: 不改 averageFlow, 不改 l4d_anti_rush_type 的语义, 只是复用 TimerTest
// 已经算好的那份采样(clients/flows/count/totalFlow), 不再单独扫一遍 flow.
//
// "队伍参考点"用流量距离定义: 采样里除该 bot 以外全体存活生还者的平均 flow 距离 —— 和上面跑图判定用的
// averageFlow 是同一套算法(平均值)与同一份样本, 只是把 bot 自己剔除; 否则 bot 自己会把参考点拉向自己,
// 无论跑多远都判不出来.
//
// 触发只看距离, 不分领先/落后: |该 bot flow - 参考点| > l4d2_anti_rush_bot_range 就传送, 所以它落在队伍
// 后面还是跑在队伍前面都会被拉回. 该阈值独立于 range_last / range_lead / warn_*, 也不叠加 crescendo 事件
// 的扩展距离(g_fEventExtended).
//
// 已跳过的情况(见 CheckBotsTeleport / CanPunishSurvivor / CanBeTeleportAnchor):
//   - 真人玩家(IsFakeClient == false) —— 他们走原有 rusher/slacker 规则;
//   - 倒地 / 挂边 / 死亡 / 被控 / 救人中 / 电梯内 / 在安全屋内;
//   - 采样里没有别的存活生还者(没有队友), 或没有可用落点 → 不传送(绝不硬造坐标);
//   - 坦克存活且 l4d_anti_rush_tanks = 0 → TimerTest 开头已整体暂停, 本函数根本不会被调用;
//   - 该 bot 还在传送冷却期内(l4d2_anti_rush_bot_teleport_cooldown, 默认 30 秒) → 不传送.
//     注意冷却只挡"传送", 不挡"检测": 检测节流(g_fBotNextCheck)照常推进, 所以冷却一结束就能立刻按最新距离判定.
void CheckBotsTeleport(const int[] clients, const float[] flows, int count, float totalFlow)
{
	if (!g_iCvarBotTeleport || !g_bNtvCheckpoint || g_fCvarBotRange <= 0.0 || count < BOT_MIN_SAMPLES)
		return;

	float now = GetGameTime();

	for (int i = 0; i < count; i++)
	{
		int client = clients[i];

		// 只管 AI 生还者: 被真人接管的身体由玩家自己负责, 交给原有规则.
		if (!IsFakeClient(client))
			continue;

		// 倒地 / 挂边 / 死亡 / 被控 / 救人中 / 电梯内 一律跳过(与原有处罚条件同一套判定).
		if (!CanPunishSurvivor(client))
			continue;

		// 安全屋内的 bot 跳过: 开局屋 / 关底屋里本身就可能离队伍平均位置很远, 传送只会打乱阵形.
		if (L4D_IsInFirstCheckpoint(client) || L4D_IsInLastCheckpoint(client))
			continue;

		// 检测节流: 同一个 bot 每 l4d2_anti_rush_bot_interval 秒最多检测一次.
		if (now < g_fBotNextCheck[client])
			continue;

		g_fBotNextCheck[client] = now + g_fCvarBotInterval;

		// 队伍参考点: 除该 bot 以外的平均值(采样里只剩 count-1 个样本).
		float refFlow = (totalFlow - flows[i]) / float(count - 1);

		// 没超出阈值就什么都不做 —— 正常跟队的 bot 不会被动到.
		if (FloatAbs(flows[i] - refFlow) <= g_fCvarBotRange)
			continue;

		// 传送冷却: 这是本规则的第二套节流, 和上面刚更新过的"检测节流"完全独立 ——
		// 检测已经照常跑了(g_fBotNextCheck 已推进), 这里只决定"能不能真的传送这一次".
		// 放在算落点之前, 冷却期内连找队友这一步都省掉; 冷却结束后当拍即可按最新距离判断.
		// (需求: 同一个 bot 两次落后传送至少间隔 l4d2_anti_rush_bot_teleport_cooldown 秒.)
		if (now < g_fBotNextTeleport[client])
			continue;

		// 落点: 采样里 flow 距离该 bot 最近的存活队友(真人或 bot 都行, 不含自己).
		int target;
		float nearest;
		for (int x = 0; x < count; x++)
		{
			if (clients[x] == client || !CanBeTeleportAnchor(clients[x]))
				continue;

			float delta = FloatAbs(flows[x] - flows[i]);
			if (target == 0 || delta < nearest)
			{
				target = clients[x];
				nearest = delta;
			}
		}

		// 没有可用的队友就放弃, 绝不自己算一个坐标出来.
		if (target == 0)
			continue;

		float pos[3];
		GetClientAbsOrigin(target, pos);
		pos[0] += BOT_TELEPORT_OFFSET;		// 小偏移, 免得和队友站在同一点互相推挤
		TeleportEntity(client, pos, NULL_VECTOR, NULL_VECTOR);

		// 传送后若卡在墙里/半空, 交给 left4dhooks 推到最近的合法位置(native 缺失时跳过, 只做原地点传送).
		if (g_bNtvWarp)
			L4D_WarpToValidPositionIfStuck(client);

		// 传送成功才进入冷却(没传送成功就走不到这里), 冷却期内该 bot 再离队只会检测不会传送.
		g_fBotNextTeleport[client] = now + g_fCvarBotCooldown;

		NotifyBotTeleport(client, now);
	}
}

// AI 生还者传送落点候选: 活着的生还者, 且位置稳定可站.
// 排除挂边(落点悬空)、被 charger 扛走 / 被 pummel 拖住(位置每帧都在动, 传过去立刻失效);
// 倒地或正被拖/扑住的队友仍然算可选 —— bot 落在旁边正好救人.
bool CanBeTeleportAnchor(int client)
{
	if (!IsClientInGame(client) || GetClientTeam(client) != 2 || !IsPlayerAlive(client))
		return false;

	if (GetEntProp(client, Prop_Send, "m_isHangingFromLedge"))
		return false;

	if (GetEntPropEnt(client, Prop_Send, "m_carryAttacker") > 0 || GetEntPropEnt(client, Prop_Send, "m_pummelAttacker") > 0)
		return false;

	return true;
}

// AI 生还者传送后的简短提示, 一行, 不刷屏:
//   - 有真人属主(idle 玩家 / 正在旁观这个身体的人)就只发给他: player 实体的 m_humanSpectatorUserID
//     存的正是"正在看/控制这个身体"的客户端 userid;
//   - 没有真人属主就发一行给生还者全队的真人(bot 不发).
// 节流沿用现有提示 cvar: warn_time = 0 或 team_notify = 0 时不发; 间隔取 team_notify_time,
// 但用独立的全局计时 g_fBotNotifyTime, 不会把原有"全队提示"的发送档期吃掉.
void NotifyBotTeleport(int bot, float now)
{
	if (g_fCvarWarnTime <= 0.0 || !g_iCvarTeamNotify)
		return;

	if (now < g_fBotNotifyTime)
		return;

	g_fBotNotifyTime = now + g_fCvarTeamNotifyTime;

	int owner = GetClientOfUserId(GetEntProp(bot, Prop_Send, "m_humanSpectatorUserID"));

	if (owner > 0 && owner <= MaxClients && IsClientInGame(owner) && !IsFakeClient(owner))
	{
		PrintToChat(owner, "\x04[防跑图]\x05你接管/旁观的 AI 生还者离队伍太远，已被传送回队伍。");
		return;
	}

	char sName[MAX_NAME_LENGTH], sMsg[128];
	GetClientName(bot, sName, sizeof(sName));

	if (sName[0])
		Format(sMsg, sizeof(sMsg), "%s(AI) 离队伍太远，已被传送回队伍。", sName);
	else
		strcopy(sMsg, sizeof(sMsg), "有 AI 生还者离队伍太远，已被传送回队伍。");

	for (int i = 1; i <= MaxClients; i++)
	{
		// 只发真人, 且只发生还者队伍; 不刷全服.
		if (IsClientInGame(i) && !IsFakeClient(i) && GetClientTeam(i) == 2)
			PrintToChat(i, "\x04[防跑图]\x05%s", sMsg);
	}
}
