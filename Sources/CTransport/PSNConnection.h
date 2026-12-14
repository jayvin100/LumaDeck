// Private control setup, called only by Transport.c. The PSN grant and
// selected console belong to this app. All media uses the common session.
#pragma once

#include "CTransport.h"
#include <chiaki/session.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/select.h>

// PSN setup has many remote steps and the library log is otherwise off.
// Keep its error, warning and progress lines for the latest attempt in
// memory, with the step that stopped it. Never enable the verbose levels,
// which print message bodies. This text can hold network addresses. The app
// stores it privately. It is never displayed or sent anywhere.
enum { PSNLogHead = 8192 };
static pthread_mutex_t psn_log_lock = PTHREAD_MUTEX_INITIALIZER;
static char psn_log_text[4 * PSNLogHead];
static size_t psn_log_used;
static atomic_bool psn_log_open;
static ChiakiLog psn_log;

static void psn_note(const char *line) {
    if (!line || !atomic_load_explicit(&psn_log_open, memory_order_relaxed)) return;
    pthread_mutex_lock(&psn_log_lock);
    size_t length = strnlen(line, 512);
    if (psn_log_used + length + 1 > sizeof(psn_log_text)) {
        // The first lines describe the network and the last ones the
        // failure. Drop whole lines from between them.
        size_t from = PSNLogHead, to = 2 * PSNLogHead;
        while (from < psn_log_used && psn_log_text[from - 1] != '\n') ++from;
        while (to < psn_log_used && psn_log_text[to - 1] != '\n') ++to;
        memmove(psn_log_text + from, psn_log_text + to, psn_log_used - to);
        psn_log_used -= to - from;
    }
    memcpy(psn_log_text + psn_log_used, line, length);
    psn_log_used += length;
    psn_log_text[psn_log_used++] = '\n';
    pthread_mutex_unlock(&psn_log_lock);
}

static void psn_log_line(ChiakiLogLevel level, const char *message, void *user) {
    (void)level;
    (void)user;
    psn_note(message);
}

static void psn_step(const char *step, int code) {
    char line[96];
    snprintf(line, sizeof(line), "LumaDeck: %s stopped with code %d", step, code);
    psn_note(line);
}

static void psn_log_begin(void) {
    pthread_mutex_lock(&psn_log_lock);
    psn_log_used = 0;
    pthread_mutex_unlock(&psn_log_lock);
    atomic_store(&psn_log_open, true);
}

_Static_assert(CHIAKI_PSN_ACCOUNT_ID_SIZE == 8, "PSN account ABI changed");
_Static_assert(sizeof(((ChiakiHolepunchDeviceInfo *)0)->device_uid) == 32, "PSN console ABI changed");
_Static_assert(sizeof(((ChiakiHolepunchDeviceInfo *)0)->device_name) == 128, "PSN label ABI changed");
_Static_assert(sizeof(((ChiakiSession *)0)->ld_psn_expected_mac) == 6, "PS5 registration ABI changed");

enum { PSNReady, PSNPreparing, PSNRequesting, PSNCancelled, PSNFinished };
enum { PSNDeviceLimit = 64 };
typedef struct {
    atomic_int state;
    // Only the serial worker reads/writes these. The cancelling thread
    // touches just state and the library's thread-safe cancellation entry.
    uint8_t uid[32];
    bool requested, worker_started;
} PSNSetup;

static bool psn_valid_grant(const char *grant) {
    if (!grant || !*grant) return false;
    for (size_t i = 0; grant[i]; ++i) {
        unsigned char c = (unsigned char)grant[i];
        if (i >= 16384 || c < 0x21 || c > 0x7e) return false;
    }
    return true;
}

// Validate the entire list before returning any choice to the UI. A disabled
// record with a duplicate UID is ambiguous too. Never select a PS5 by name.
static bool psn_valid_list(const ChiakiHolepunchDeviceInfo *list, size_t count) {
    if (count > PSNDeviceLimit || (count && !list)) return false;
    for (size_t i = 0; i < count; ++i) {
        if (list[i].type != CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS5 ||
            !memcmp(list[i].device_uid, (const uint8_t[32]){0}, 32)) return false;
        for (size_t j = 0; j < i; ++j)
            if (!memcmp(list[i].device_uid, list[j].device_uid, 32)) return false;
    }
    return true;
}

static bool psn_matches_pair(const uint8_t *current_mac, const uint8_t *bound_mac,
                             const uint8_t *account, const uint8_t *bound_account,
                             const uint8_t *uid) {
    return current_mac && bound_mac && account && bound_account && uid &&
           memcmp(uid, (const uint8_t[32]){0}, 32) &&
           memcmp(bound_mac, (const uint8_t[6]){0}, 6) &&
           memcmp(bound_account, (const uint8_t[8]){0}, 8) &&
           !memcmp(current_mac, bound_mac, 6) && !memcmp(account, bound_account, 8);
}

// Port guessing probes from 250 sockets at once. A launched app starts with
// 256 descriptors. Stop at FD_SETSIZE because libchiaki still uses select.
static void psn_allow_probes(void) {
    struct rlimit limit;
    if (getrlimit(RLIMIT_NOFILE, &limit) || limit.rlim_cur >= FD_SETSIZE) return;
    limit.rlim_cur = limit.rlim_max < FD_SETSIZE ? limit.rlim_max : FD_SETSIZE;
    (void)setrlimit(RLIMIT_NOFILE, &limit);
}

// Many travelling networks give each destination a different outside port,
// so the port PlayStation's lookup reports is not the one the PS5 must
// reach. Use the library's own remedy whenever the router rewrites the
// port: offer the neighbouring ports and probe from many sockets.
static void psn_guess_ports(ChiakiHolepunchSession handle) {
    psn_allow_probes();
    chiaki_holepunch_session_force_port_guessing(handle, true);
}

static bool psn_connect(PSNSetup *setup, ChiakiSession *session, void *context, LDPSNGate may_request) {
    ChiakiHolepunchSession handle = session->holepunch_session;
    if (!may_request || !session->connect_info.ps5 || session->auto_regist ||
        session->ld_remote || session->ld_dial || !may_request(context, false)) {
        psn_step("precondition", 0);
        return false;
    }

    // UPnP discovery is optional. Omit it so the library never installs
    // port mappings on the travelling network.
    if (atomic_load(&setup->state) != PSNPreparing) return false;
    psn_guess_ports(handle);
    ChiakiErrorCode err = chiaki_holepunch_session_create(handle);
    if (err != CHIAKI_ERR_SUCCESS) { psn_step("session create", (int)err); return false; }
    psn_note("LumaDeck: PSN session created");
    if (atomic_load(&setup->state) != PSNPreparing) return false;
    err = holepunch_session_create_offer(handle);
    if (err != CHIAKI_ERR_SUCCESS) { psn_step("offer", (int)err); return false; }
    psn_note("LumaDeck: offer prepared");
    if (atomic_load(&setup->state) != PSNPreparing) return false;
    if (!may_request(context, true)) { psn_step("final local check", 0); return false; }

    // Cancellation and the one wake-capable request compete for the same
    // transition. Once claimed, even a timeout may have reached the PS5.
    int expected = PSNPreparing;
    if (!atomic_compare_exchange_strong(&setup->state, &expected, PSNRequesting)) return false;
    setup->requested = true;
    err = chiaki_holepunch_session_start(handle, setup->uid, CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS5);
    if (err != CHIAKI_ERR_SUCCESS) { psn_step("console request", (int)err); return false; }
    psn_note("LumaDeck: console request accepted");
    if (atomic_load(&setup->state) != PSNRequesting) return false;
    err = chiaki_holepunch_session_punch_hole(handle, CHIAKI_HOLEPUNCH_PORT_TYPE_CTRL);
    if (err != CHIAKI_ERR_SUCCESS) { psn_step("control connection", (int)err); return false; }
    psn_note("LumaDeck: control connection open");
    if (atomic_load(&setup->state) != PSNRequesting) return false;

    // Registration and the data offer belong to the libchiaki session thread.
    // If cancellation races its creation, ld_stop still owes it a join.
    setup->worker_started = chiaki_session_start(session) == CHIAKI_ERR_SUCCESS;
    if (!setup->worker_started) psn_step("session thread", 1);
    return setup->worker_started;
}
