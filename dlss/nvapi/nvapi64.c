/* NivoVK clean-room NVAPI stand-in (nvapi64.dll) for Vulkan Streamline DLSS games (e.g. PoE 2).
 * Copyright 2026 Sercan Firat, Nivogli. SPDX-License-Identifier: Apache-2.0
 *
 * No NVIDIA code or SDK files are included. Implements only the minimal public QueryInterface
 * entries that Streamline's sl.common.dll checks to recognize an RTX GPU and match its DXGI LUID,
 * then lets sl.dlss.dll hand off to NivoVK's Vulkan NGX stand-in (C:\ngxcore\nvngx.dll).
 *
 * Build: x86_64-w64-mingw32-clang -O2 -shared -o nvapi64.dll nvapi64.c -ldxgi -ldxguid
 */
#define COBJMACROS
#include <windows.h>
#include <dxgi.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stdarg.h>

typedef int32_t NvAPI_Status;
#define NVAPI_OK 0
#define NVAPI_ERROR -1
#define NVAPI_INVALID_ARGUMENT -5
#define NVAPI_MAX_PHYSICAL_GPUS 64

static CRITICAL_SECTION g_lk;
static FILE *g_log;
static LUID g_luid;
static int g_have_luid;

static int g_log_checked;

static void logm(const char *fmt, ...)
{
	EnterCriticalSection(&g_lk);
	if (!g_log_checked) {
		g_log_checked = 1;
		char p[MAX_PATH];
		DWORD n = GetEnvironmentVariableA("NVAPISTUB_LOG", p, sizeof p);
		if (n && n < sizeof p) g_log = fopen(p, "a");
	}
	if (g_log) {
		SYSTEMTIME t;
		GetLocalTime(&t);
		fprintf(g_log, "%02d:%02d:%02d.%03d [%lu] ",
		        t.wHour, t.wMinute, t.wSecond, t.wMilliseconds, GetCurrentThreadId());
		va_list a;
		va_start(a, fmt);
		vfprintf(g_log, fmt, a);
		va_end(a);
		fputc('\n', g_log);
		fflush(g_log);
	}
	LeaveCriticalSection(&g_lk);
}

static LUID get_dxgi_luid(void)
{
	EnterCriticalSection(&g_lk);
	if (!g_have_luid) {
		IDXGIFactory1 *fac = NULL;
		if (SUCCEEDED(CreateDXGIFactory1(&IID_IDXGIFactory1, (void **)&fac)) && fac) {
			IDXGIAdapter1 *ad = NULL;
			if (SUCCEEDED(IDXGIFactory1_EnumAdapters1(fac, 0, &ad)) && ad) {
				DXGI_ADAPTER_DESC1 desc;
				memset(&desc, 0, sizeof desc);
				if (SUCCEEDED(IDXGIAdapter1_GetDesc1(ad, &desc))) {
					g_luid = desc.AdapterLuid;
					g_have_luid = 1;
					logm("DXGI adapter 0 LUID = %08lx:%08lx vendor=0x%04x device=0x%04x",
					     (unsigned long)g_luid.HighPart, (unsigned long)g_luid.LowPart,
					     desc.VendorId, desc.DeviceId);
				}
				IDXGIAdapter1_Release(ad);
			}
			IDXGIFactory1_Release(fac);
		}
	}
	LUID out = g_luid;
	LeaveCriticalSection(&g_lk);
	return out;
}

static void *const kFakePhysGpu = (void *)(uintptr_t)0x10DE0001u;
static void *const kFakeLogGpu  = (void *)(uintptr_t)0x10DE0002u;

static NvAPI_Status st_Initialize(void)
{
	logm("NvAPI_Initialize -> OK");
	get_dxgi_luid();
	return NVAPI_OK;
}

static NvAPI_Status st_Unload(void)
{
	logm("NvAPI_Unload -> OK");
	return NVAPI_OK;
}

static NvAPI_Status st_SYS_GetDriverAndBranchVersion(uint32_t *ver, char *branch)
{
	if (ver) *ver = 59690u;
	if (branch) strcpy(branch, "r596_00");
	logm("NvAPI_SYS_GetDriverAndBranchVersion -> 596.90");
	return NVAPI_OK;
}

static NvAPI_Status st_EnumPhysicalGPUs(void *handles[NVAPI_MAX_PHYSICAL_GPUS], uint32_t *count)
{
	if (!handles || !count) return NVAPI_INVALID_ARGUMENT;
	handles[0] = kFakePhysGpu;
	*count = 1;
	logm("NvAPI_EnumPhysicalGPUs -> 1");
	return NVAPI_OK;
}

static NvAPI_Status st_EnumLogicalGPUs(void *handles[NVAPI_MAX_PHYSICAL_GPUS], uint32_t *count)
{
	if (!handles || !count) return NVAPI_INVALID_ARGUMENT;
	handles[0] = kFakeLogGpu;
	*count = 1;
	logm("NvAPI_EnumLogicalGPUs -> 1");
	return NVAPI_OK;
}

static NvAPI_Status st_GetLogicalGPUFromPhysicalGPU(void *phys, void **logOut)
{
	(void)phys;
	if (!logOut) return NVAPI_INVALID_ARGUMENT;
	*logOut = kFakeLogGpu;
	logm("NvAPI_GetLogicalGPUFromPhysicalGPU -> %p", kFakeLogGpu);
	return NVAPI_OK;
}

typedef struct {
	uint32_t version;
	void *pOSAdapterId;
	uint32_t physicalGpuCount;
	void *physicalGpuHandles[NVAPI_MAX_PHYSICAL_GPUS];
	uint32_t reserved[8];
} nv_logical_gpu_data_v1;

static NvAPI_Status st_GPU_GetLogicalGpuInfo(void *logGpu, nv_logical_gpu_data_v1 *data)
{
	(void)logGpu;
	if (!data || !data->pOSAdapterId) return NVAPI_INVALID_ARGUMENT;
	LUID luid = get_dxgi_luid();
	memcpy(data->pOSAdapterId, &luid, sizeof(LUID));
	data->physicalGpuCount = 1;
	data->physicalGpuHandles[0] = kFakePhysGpu;
	logm("NvAPI_GPU_GetLogicalGpuInfo -> LUID %08lx:%08lx",
	     (unsigned long)luid.HighPart, (unsigned long)luid.LowPart);
	return NVAPI_OK;
}

typedef struct {
	uint32_t version;
	uint32_t architecture_id;
	uint32_t implementation_id;
	uint32_t revision_id;
} nv_gpu_arch_info;

static NvAPI_Status st_GPU_GetArchInfo(void *gpu, nv_gpu_arch_info *info)
{
	(void)gpu;
	if (!info) return NVAPI_INVALID_ARGUMENT;
	info->architecture_id = 0x190u;    /* Ada Lovelace (AD100) */
	info->implementation_id = 0x3u;    /* AD103 (RTX 4080) */
	info->revision_id = 0xA1u;
	logm("NvAPI_GPU_GetArchInfo -> arch=0x%x impl=0x%x", info->architecture_id, info->implementation_id);
	return NVAPI_OK;
}

static NvAPI_Status st_GPU_GetFullName(void *gpu, char name[64])
{
	(void)gpu;
	if (!name) return NVAPI_INVALID_ARGUMENT;
	strcpy(name, "NVIDIA GeForce RTX 4080");
	return NVAPI_OK;
}

static NvAPI_Status st_GPU_GetPCIIdentifiers(void *gpu, uint32_t *devId, uint32_t *subSys,
                                             uint32_t *rev, uint32_t *ext)
{
	(void)gpu;
	if (devId) *devId = 0x270410DEu;
	if (subSys) *subSys = 0u;
	if (rev) *rev = 0xA1u;
	if (ext) *ext = 0x2704u;
	return NVAPI_OK;
}

static NvAPI_Status st_GPU_GetAdapterIdFromPhysicalGpu(void *gpu, void *pOSAdapterId)
{
	(void)gpu;
	if (!pOSAdapterId) return NVAPI_INVALID_ARGUMENT;
	LUID luid = get_dxgi_luid();
	memcpy(pOSAdapterId, &luid, sizeof(LUID));
	logm("NvAPI_GPU_GetAdapterIdFromPhysicalGpu -> LUID %08lx:%08lx",
	     (unsigned long)luid.HighPart, (unsigned long)luid.LowPart);
	return NVAPI_OK;
}

__declspec(dllexport) void *nvapi_QueryInterface(uint32_t id)
{
	switch (id) {
	case 0x0150E828u: return (void *)st_Initialize;
	case 0xD22BDD7Eu: return (void *)st_Unload;
	case 0x2926AAADu: return (void *)st_SYS_GetDriverAndBranchVersion;
	case 0xE5AC921Fu: return (void *)st_EnumPhysicalGPUs;
	case 0x48B3EA59u: return (void *)st_EnumLogicalGPUs;
	case 0xADD604D1u: return (void *)st_GetLogicalGPUFromPhysicalGPU;
	case 0x842B066Eu: return (void *)st_GPU_GetLogicalGpuInfo;
	case 0xD8265D24u: return (void *)st_GPU_GetArchInfo;
	case 0xCEEE8E9Fu: return (void *)st_GPU_GetFullName;
	case 0x2DDFB66Eu: return (void *)st_GPU_GetPCIIdentifiers;
	case 0x0FF07FDEu: return (void *)st_GPU_GetAdapterIdFromPhysicalGpu;
	default:
		logm("nvapi_QueryInterface(0x%08x) -> NULL (unhandled)", id);
		return NULL;
	}
}

BOOL WINAPI DllMain(HINSTANCE h, DWORD reason, void *res)
{
	(void)h; (void)res;
	if (reason == DLL_PROCESS_ATTACH) {
		InitializeCriticalSection(&g_lk);
		logm("nvapi64.dll loaded (pid %lu)", GetCurrentProcessId());
	} else if (reason == DLL_PROCESS_DETACH) {
		if (g_log) { fclose(g_log); g_log = NULL; }
		DeleteCriticalSection(&g_lk);
	}
	return TRUE;
}
