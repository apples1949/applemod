#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>

#define PLUGIN_VERSION "1.1"

public Plugin myinfo = 
{
	name = "[L4D2] SG552 Rate of Fire Patch",
	author = "Forgetest",
	description = "Restore normal rate of fire on scoping.",
	version = PLUGIN_VERSION,
	url = "https://github.com/Target5150/MoYu_Server_Stupid_Plugins"
};

#define GAMEDATA_FILE "l4d2_sg552_firerate_patch"
#define GAMEDATA_TEMP_FILE "l4d2_sg552_firerate_patch.temp"

Address g_pfnGetRateOfFire;

public void OnPluginStart()
{
	GameData gc = new GameData(GAMEDATA_FILE);
	if (!gc)
		SetFailState("Missing gamedata \""...GAMEDATA_FILE..."\"");
	
	int os = gc.GetOffset("OS");
	if (os == -1)
	{
		delete gc;
		SetFailState("Missing offset \"OS\"");
	}
	
	Address pflFireRate = gc.GetMemSig("0.13500001");
	if (pflFireRate == Address_Null)
	{
		delete gc;
		SetFailState("Missing signature \"0.13500001\"");
	}
	
	char sPath[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, sPath, sizeof(sPath), "gamedata/"...GAMEDATA_TEMP_FILE...".txt");
	
	/* 每次启动都重新取运行时签名: ASLR 会让上一次文件里的地址失效.
	   先算好本次地址, 再无条件覆盖临时 gamedata; 绝不能复用残留文件. */
	char buffer[128];
	if (!gc.GetKeyValue("temp_sig_pattern", buffer, sizeof(buffer)))
	{
		delete gc;
		SetFailState("Missing key \"temp_sig_pattern\"");
	}
	
	int len = strlen(buffer);
	AddressToSignature(pflFireRate, buffer[len], sizeof(buffer) - len);
	
	File f = OpenFile(sPath, "w");
	if (f == null)
	{
		delete gc;
		LogError("Failed to open temporary gamedata \"%s\" for writing (read-only mount?)", sPath);
		SetFailState("Failed to open temporary gamedata \"%s\" for writing (read-only mount?)", sPath);
	}
	
	bool writeOk = f.WriteLine("\"Games\"");
	writeOk = f.WriteLine("{") && writeOk;
	writeOk = f.WriteLine("	\"left4dead2\"") && writeOk;
	writeOk = f.WriteLine("	{") && writeOk;
	writeOk = f.WriteLine("		\"Signatures\"") && writeOk;
	writeOk = f.WriteLine("		{") && writeOk;
	writeOk = f.WriteLine("			\"temp_sig\"") && writeOk;
	writeOk = f.WriteLine("			{") && writeOk;
	writeOk = f.WriteLine("				\"library\"		\"server\"") && writeOk;
	writeOk = f.WriteLine("				\"%s\"		\"%s\"", os ? "linux" : "windows", buffer) && writeOk;
	writeOk = f.WriteLine("			}") && writeOk;
	writeOk = f.WriteLine("		}") && writeOk;
	writeOk = f.WriteLine("	}") && writeOk;
	writeOk = f.WriteLine("}") && writeOk;
	
	if (!writeOk)
	{
		delete f;
		delete gc;
		SetFailState("Failed to write temporary gamedata \"%s\"", sPath);
	}
	
	if (!f.Flush())
	{
		delete f;
		delete gc;
		SetFailState("Failed to flush temporary gamedata \"%s\"", sPath);
	}
	
	/* delete 关闭文件句柄; 上面的写入已经做过成功检查 */
	delete f;
	delete gc;
	
	gc = new GameData(GAMEDATA_TEMP_FILE);
	if (!gc)
		SetFailState("Failed to load temporary gamedata \"%s\"", sPath);
	
	g_pfnGetRateOfFire = gc.GetMemSig("temp_sig");
	if (g_pfnGetRateOfFire == Address_Null)
	{
		delete gc;
		SetFailState("Failed to get function address from temp sig");
	}
	
	delete gc;
	
	/* 删除失败不阻止插件运行; 下次启动会重新生成并覆盖该临时文件 */
	if (!DeleteFile(sPath))
		LogError("Failed to delete temporary gamedata file (%s); the next load will overwrite it.", sPath);
	
	TogglePatchJump(true);
}

public void OnPluginEnd()
{
	TogglePatchJump(false);
}

void TogglePatchJump(bool toggle)
{
	static bool state = false;
	static int orig_byte = -1;
	
	if (toggle == state)
		return;
	
	if (toggle)
	{
		int byte = LoadFromAddress(g_pfnGetRateOfFire, NumberType_Int8);
		switch (byte)
		{
			case 0x74: StoreToAddress(g_pfnGetRateOfFire, 0xEB, NumberType_Int8);
			case 0x75: StoreToAddress(g_pfnGetRateOfFire, 0x9090, NumberType_Int16);
			default:
			{
				SetFailState("Unexpected byte 0x%X for jump patch", byte);
			}
		}
		
		state = true;
		orig_byte = byte;
	}
	else if (orig_byte != -1)
	{
		StoreToAddress(g_pfnGetRateOfFire, orig_byte, NumberType_Int8);
		state = false;
		orig_byte = -1;
	}
}

void AddressToSignature(Address addr, char[] buffer, int maxlength)
{
	for (int i = 0; i < 4; ++i)
	{
		FormatEx(buffer[i * 4], maxlength - i * 4, "\\x%02X", ((view_as<int>(addr) >> (i * 8)) & 0xFF));
	}
}