// What happens to a folder's files when a program gives the folder rights and lets the files inherit them, as Battle.net
// does: every file has to stay readable, and setting the same rights again must not make the list grow.
// Copyright 2027 Sercan Firat, Nivogli. Apache-2.0.
//
//   <llvm-mingw>/bin/x86_64-w64-mingw32-clang tests/folder_rights.c -ladvapi32 -o folder_rights.exe
//
// Start NivoVK's wineserver for an empty prefix first: Wine on its own starts Mach9's, which has no patch 0001.
#include <windows.h>
#include <aclapi.h>
#include <sddl.h>
#include <stdio.h>
static DWORD aces(const WCHAR *p) { ACL *a; PSECURITY_DESCRIPTOR sd; if (GetNamedSecurityInfoW(p, SE_FILE_OBJECT, 4, 0, 0, &a, 0, &sd)) return 999; return a ? a->AceCount : 0; }
static DWORD inherit(const WCHAR *p) { ACL e; InitializeAcl(&e, sizeof e, ACL_REVISION); return SetNamedSecurityInfoW((WCHAR *)p, SE_FILE_OBJECT, 4, 0, 0, &e, 0); }
static DWORD again(const WCHAR *p) { ACL *a; PSECURITY_DESCRIPTOR sd; DWORD r = GetNamedSecurityInfoW(p, SE_FILE_OBJECT, 4, 0, 0, &a, 0, &sd); return r ? r : SetNamedSecurityInfoW((WCHAR *)p, SE_FILE_OBJECT, 4, 0, 0, a, 0); }
static int readable(const WCHAR *p) { HANDLE h = CreateFileW(p, GENERIC_READ, 1, 0, OPEN_EXISTING, 0, 0); if (h == INVALID_HANDLE_VALUE) return 0; CloseHandle(h); return 1; }
int main(void) {
  const WCHAR *top = L"C:\\acltest", *mid = L"C:\\acltest\\app", *sub = L"C:\\acltest\\app\\sub", *f = L"C:\\acltest\\app\\x.dll", *g = L"C:\\acltest\\app\\sub\\y.dll";
  CreateDirectoryW(top, 0); CreateDirectoryW(mid, 0); CreateDirectoryW(sub, 0);
  CloseHandle(CreateFileW(f, GENERIC_WRITE, 0, 0, CREATE_ALWAYS, 0, 0)); CloseHandle(CreateFileW(g, GENERIC_WRITE, 0, 0, CREATE_ALWAYS, 0, 0));
  PSECURITY_DESCRIPTOR sd; ACL *a; BOOL have, def;
  ConvertStringSecurityDescriptorToSecurityDescriptorA("D:(A;OICI;FA;;;BA)(A;OICI;FA;;;BU)(A;OICI;FA;;;IU)", 1, &sd, 0); GetSecurityDescriptorDacl(sd, &have, &a, &def);
  DWORD e = SetNamedSecurityInfoW((WCHAR *)top, SE_FILE_OBJECT, 4, 0, 0, a, 0), e1 = inherit(mid), e2 = inherit(f), e3 = inherit(sub), e4 = inherit(g);
  DWORD n = aces(mid); for (int i = 0; i < 20; i++) again(mid);
  printf("set %lu %lu %lu %lu %lu; entries top %lu mid %lu, after 20 more times %lu; file readable %d, deeper file readable %d\n", e, e1, e2, e3, e4, aces(top), n, aces(mid), readable(f), readable(g));
  return !(readable(f) && readable(g) && n && aces(mid) == n); }
