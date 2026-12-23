// Android: replaces the ICU data table Foundation links (icudt76_dat in lib_FoundationICU.a, 34 MB, every locale) with
// a trimmed one that Scripts/android/build.sh writes to icu-data/icudt76l.dat (Scripts/android/icu_data.py: English
// plus JUST_ICU_LOCALES). Defining the symbol here keeps the linker from pulling ICU's own data object. Without the
// file (JUST_ICU_LOCALES=all) nothing is defined and the full table is linked as before.
#if defined(__ANDROID__) && __has_include("icu-data/icudt76l.dat")
__attribute__((aligned(16), used, visibility("hidden"))) const unsigned char icudt76_dat[] = {
#embed "icu-data/icudt76l.dat"
};
#endif

// The phone's own ICU data (ANDROID.md, "Size"). Android ships every locale's data in the file android.icu uses
// (/apex/com.android.i18n/etc/icu/icudtNNl.dat on Android 11+, com.android.runtime on 10). When the library loads, this
// maps that file and adds it as ICU common data in front of the linked table, so Intl and toLocaleString format every
// locale the phone has, with the phone's CLDR version and time zone data, as android.icu does. The file is mapped
// copy-on-write and only its item names are rewritten (icudt75l/... -> icudt76l/..., same length); nothing is copied.
// From the phone: every locale bundle (each tree's pool.res must come from the same file as the bundles using it, so
// English comes from the phone too), each tree's res_index (the phone's locale list), all of coll/ (a language's
// collation tailoring is built against the root collation of the same file) and the time zone data (zone/,
// zoneinfo64, timezoneTypes, metaZones, windowsZones: updated with the phone). Everything else the linked table also
// has (Unicode properties, normalization, collation root, break rules, supplementalData, likely subtags, plural and
// numbering rules ...) stays the linked table's, matching this ICU's code: the phone's copy is hidden by changing the
// last letter of its name to '_', which keeps the names sorted. ICU also skips an item whose format it does not accept
// and takes the linked table's.
// JUST_ICU_SYSTEM=0 turns this off (linked table only, as the plain CLI off Android); JUST_ICU_DEBUG=1 logs it.
#if defined(__ANDROID__)
#include <dirent.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
extern void swift_udata_setCommonData(const void* data, int* err);
extern const unsigned char icudt76_dat[];

typedef struct { const uint8_t* base; uint32_t count; } just_icu_toc;
static just_icu_toc just_icu_toc_of(const uint8_t* p) {
    just_icu_toc t = { p + *(const uint16_t*)p, 0 };
    t.count = *(const uint32_t*)t.base;
    return t;
}
static const char* just_icu_name(just_icu_toc t, uint32_t i) { return (const char*)t.base + ((const uint32_t*)(t.base + 4))[2 * i]; }
static int just_icu_has(just_icu_toc t, const char* name) {
    uint32_t lo = 0, hi = t.count;
    while (lo < hi) {
        uint32_t mid = (lo + hi) / 2;
        int c = strcmp(just_icu_name(t, mid), name);
        if (c == 0) return 1;
        if (c < 0) lo = mid + 1; else hi = mid;
    }
    return 0;
}
// Taken from the phone even when the linked table has it (see above).
static int just_icu_from_phone(const char* name) {
    const char* leaf = strrchr(name, '/'); leaf = leaf ? leaf + 1 : name;
    if (strncmp(name + 9, "zone/", 5) == 0) return 1;
    if (strncmp(name + 9, "coll/", 5) == 0) return 1;   // tailorings are built against their own root (ucadata.icu)
    if (!strcmp(leaf, "pool.res") || !strcmp(leaf, "res_index.res") || !strcmp(leaf, "root.res")) return 1;
    if (!strcmp(leaf, "zoneinfo64.res") || !strcmp(leaf, "timezoneTypes.res") || !strcmp(leaf, "metaZones.res")
        || !strcmp(leaf, "windowsZones.res")) return 1;
    // a locale bundle: ll[l][_...].res
    size_t n = 0;
    while (leaf[n] >= 'a' && leaf[n] <= 'z') n++;
    return (n == 2 || n == 3) && (leaf[n] == '_' || !strcmp(leaf + n, ".res"));
}

static int just_icu_find(char* buf, size_t n) {
    const char* dirs[] = {"/apex/com.android.i18n/etc/icu", "/apex/com.android.runtime/etc/icu"};
    for (int i = 0; i < 2; i++) {
        DIR* d = opendir(dirs[i]);
        if (!d) continue;
        struct dirent* e;
        while ((e = readdir(d))) {
            const char* f = e->d_name;
            if (strlen(f) == 12 && strncmp(f, "icudt", 5) == 0 && f[5] >= '0' && f[5] <= '9' && f[6] >= '0' && f[6] <= '9'
                && strcmp(f + 7, "l.dat") == 0) {
                snprintf(buf, n, "%s/%s", dirs[i], f);
                closedir(d);
                return 1;
            }
        }
        closedir(d);
    }
    return 0;
}

// Checks the whole table before anything is written: header (magic, little-endian ASCII "CmnD"), table bounds, every
// name inside the file, NUL-terminated and "icudtNNl/"-prefixed, every data offset inside the file. NULL = usable.
static const char* just_icu_check(const uint8_t* p, size_t size) {
    if (size < 32 || p[2] != 0xda || p[3] != 0x27) return "not ICU data";
    if (p[8] != 0 || p[9] != 0 || memcmp(p + 12, "CmnD", 4) != 0) return "not little-endian ASCII common data";
    uint16_t hsize = *(const uint16_t*)p;
    if ((size_t)hsize + 4 > size) return "truncated";
    const uint8_t* base = p + hsize;
    size_t tsize = size - hsize;
    uint32_t count = *(const uint32_t*)base;
    if (count == 0 || 4 + 8ull * count > tsize) return "bad item count";
    const uint32_t* toc = (const uint32_t*)(base + 4);
    for (uint32_t i = 0; i < count; i++) {
        uint32_t no = toc[2 * i], dof = toc[2 * i + 1];
        if (no >= tsize || dof > tsize) return "offset outside the file";
        const char* name = (const char*)base + no;
        if (!memchr(name, 0, tsize - no)) return "name not terminated";
        if (strlen(name) < 10 || strncmp(name, "icudt", 5) != 0 || name[5] < '0' || name[5] > '9' || name[6] < '0'
            || name[6] > '9' || name[7] != 'l' || name[8] != '/') return "unexpected item name";
    }
    return NULL;
}

__attribute__((constructor)) static void just_icu_system_data(void) {
    const char* off = getenv("JUST_ICU_SYSTEM");
    const char* dbg = getenv("JUST_ICU_DEBUG");
    int debug = dbg && dbg[0] == '1';
    if (off && off[0] == '0') return;
    char path[256];
    const char* override = getenv("JUST_ICU_SYSTEM_FILE");   // tests: another file in place of the phone's
    if (override) snprintf(path, sizeof path, "%s", override);
    else if (!just_icu_find(path, sizeof path)) { if (debug) fprintf(stderr, "[JustICU] no system ICU data\n"); return; }
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) { if (debug) fprintf(stderr, "[JustICU] %s: cannot open\n", path); return; }
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size <= 0) { close(fd); if (debug) fprintf(stderr, "[JustICU] %s: empty\n", path); return; }
    size_t size = (size_t)st.st_size;
    uint8_t* p = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE, fd, 0);
    close(fd);
    if (p == MAP_FAILED) { if (debug) fprintf(stderr, "[JustICU] %s: cannot map\n", path); return; }
    const char* bad = just_icu_check(p, size);
    if (bad) { munmap(p, size); if (debug) fprintf(stderr, "[JustICU] %s: %s, not used\n", path, bad); return; }
    uint8_t* base = p + *(uint16_t*)p;
    uint32_t count = *(uint32_t*)base, hidden = 0;
    just_icu_toc linked = just_icu_toc_of(icudt76_dat);
    for (uint32_t i = 0; i < count; i++) {
        char* name = (char*)base + ((uint32_t*)(base + 4))[2 * i];
        name[5] = '7'; name[6] = '6';
        if (just_icu_has(linked, name) && !just_icu_from_phone(name)) { name[strlen(name) - 1] = '_'; hidden++; }
    }
    mprotect(p, size, PROT_READ);
    int err = 0;
    swift_udata_setCommonData(p, &err);
    if (err > 0) { munmap(p, size); if (debug) fprintf(stderr, "[JustICU] %s: ICU refused it (error %d)\n", path, err); return; }
    if (debug) fprintf(stderr, "[JustICU] %s: %u items, %u kept from the linked table, error %d\n", path, count, hidden, err);
}
#endif
