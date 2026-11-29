/* ngxtrust: trust (or untrust) a NivoVK-local CA in the Wine prefix's machine Root store,
 * then optionally check a DLL's Authenticode signature the way the game's NGX loader does.
 * Copyright 2026 Sercan Firat, Nivogli. Apache-2.0.
 *
 *   ngxtrust.exe add    <ca.der> [<file-to-verify>]   exit 0 = CA trusted (and file verifies)
 *   ngxtrust.exe remove <ca.der>                       exit 0 = CA no longer in the store
 *
 * Only ever run inside the NivoVK prefix: the store it changes belongs to that prefix.
 * Build: x86_64-w64-mingw32-clang -O1 -municode -mconsole -o ngxtrust.exe ngxtrust.c -lwintrust -lcrypt32
 */
#include <windows.h>
#include <wintrust.h>
#include <softpub.h>
#include <wincrypt.h>
#include <stdio.h>
#include <stdlib.h>

static BYTE *read_file(const wchar_t *path, DWORD *len) {
	HANDLE h = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, 0, NULL);
	if (h == INVALID_HANDLE_VALUE) return NULL;
	DWORD size = GetFileSize(h, NULL);
	BYTE *buf = (size > 0 && size < (1u << 20)) ? malloc(size) : NULL;
	DWORD got = 0;
	if (buf && !(ReadFile(h, buf, size, &got, NULL) && got == size)) { free(buf); buf = NULL; }
	CloseHandle(h);
	*len = size;
	return buf;
}

static HCERTSTORE open_root(void) {
	return CertOpenStore(CERT_STORE_PROV_SYSTEM_W, 0, 0,
		CERT_SYSTEM_STORE_LOCAL_MACHINE | CERT_STORE_OPEN_EXISTING_FLAG, L"Root");
}

static int add_ca(const BYTE *der, DWORD len) {
	HCERTSTORE s = open_root();
	if (!s) { fprintf(stderr, "ngxtrust: open Root store failed: %lu\n", GetLastError()); return 0; }
	BOOL ok = CertAddEncodedCertificateToStore(s, X509_ASN_ENCODING, der, len,
		CERT_STORE_ADD_REPLACE_EXISTING, NULL);
	if (!ok) fprintf(stderr, "ngxtrust: add CA failed: %lu\n", GetLastError());
	CertCloseStore(s, 0);
	return ok;
}

static int remove_ca(const BYTE *der, DWORD len) {
	PCCERT_CONTEXT want = CertCreateCertificateContext(X509_ASN_ENCODING, der, len);
	if (!want) { fprintf(stderr, "ngxtrust: bad certificate file\n"); return 0; }
	HCERTSTORE s = open_root();
	int ok = 0;
	if (s) {
		PCCERT_CONTEXT found = CertFindCertificateInStore(s, X509_ASN_ENCODING, 0,
			CERT_FIND_EXISTING, want, NULL);
		/* CertDeleteCertificateFromStore frees the context it is given. */
		ok = found ? CertDeleteCertificateFromStore(found) : 1;
		CertCloseStore(s, 0);
	}
	CertFreeCertificateContext(want);
	if (!ok) fprintf(stderr, "ngxtrust: remove CA failed: %lu\n", GetLastError());
	return ok;
}

static int verify(const wchar_t *path) {
	WINTRUST_FILE_INFO fi = { sizeof fi };
	fi.pcwszFilePath = path;
	GUID action = WINTRUST_ACTION_GENERIC_VERIFY_V2;
	WINTRUST_DATA wd = { sizeof wd };
	wd.dwUIChoice = WTD_UI_NONE;
	wd.fdwRevocationChecks = WTD_REVOKE_NONE;
	wd.dwUnionChoice = WTD_CHOICE_FILE;
	wd.pFile = &fi;
	wd.dwStateAction = WTD_STATEACTION_VERIFY;
	LONG r = WinVerifyTrust((HWND)INVALID_HANDLE_VALUE, &action, &wd);
	wd.dwStateAction = WTD_STATEACTION_CLOSE;
	WinVerifyTrust((HWND)INVALID_HANDLE_VALUE, &action, &wd);
	printf("ngxtrust: WinVerifyTrust = 0x%08lx\n", (unsigned long)r);
	return r == 0;
}

int wmain(int argc, wchar_t **argv) {
	if (argc < 3) {
		fprintf(stderr, "usage: ngxtrust add <ca.der> [<file>] | remove <ca.der>\n");
		return 2;
	}
	DWORD len = 0;
	BYTE *der = read_file(argv[2], &len);
	if (!der) { fprintf(stderr, "ngxtrust: cannot read %ls\n", argv[2]); return 2; }
	int ok;
	if (!wcscmp(argv[1], L"add")) {
		ok = add_ca(der, len) && (argc < 4 || verify(argv[3]));
	} else if (!wcscmp(argv[1], L"remove")) {
		ok = remove_ca(der, len);
	} else {
		fprintf(stderr, "ngxtrust: unknown command %ls\n", argv[1]);
		ok = 0;
	}
	free(der);
	return ok ? 0 : 1;
}
