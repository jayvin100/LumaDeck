#pragma once
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
typedef struct LDSession LDSession;
typedef struct {
    uint32_t buttons;
    uint8_t l2, r2;
    int16_t lx, ly, rx, ry;
    float gyroX, gyroY, gyroZ, accelX, accelY, accelZ, qx, qy, qz, qw;
    int8_t touch0, touch1;
    uint16_t x0, y0, x1, y1;
} LDInput;
typedef struct { uint8_t mode, parameters[10]; } LDTrigger;
typedef struct { LDTrigger left, right; } LDTriggerEffects;
// Durations and optional measurements only. No packet or frame identifiers.
typedef struct {
    uint64_t queueUS, assemblyUS;
    uint32_t expiries, skipped, target;
    double rtt, loss;
    bool delivered, matched, repaired, noParity, hasTarget, hasRTT, hasLoss;
} LDVideoTiming;
typedef struct {
    void *context;
    void (*event)(void *, int status); // 1 connected, 2 quit/retryable, 3 quit/fatal, 4 login PIN required, 5 restricted display, 6 display resumed, 7 wrong PSN console
    bool (*video)(void *, const uint8_t *, size_t, int32_t lost, bool recovered, LDVideoTiming);
    void (*videoFECFailure)(void *);
    void (*audioFormat)(void *, uint32_t rate, uint32_t channels);
    void (*audio)(void *, const int16_t *, size_t frames);
    void (*audioIssue)(void *, bool concealmentRequested, bool decoderProducedNoPCM);
    void (*rumble)(void *, uint8_t left, uint8_t right);
    void (*triggers)(void *, LDTriggerEffects effects);
} LDCallbacks;
// Caller validates fixed-length fields. All calls run on a serial worker. No logging.
bool ld_pair(const char *host, const uint8_t *account8, uint32_t pin, uint8_t *mac6, uint8_t *reg16, uint8_t *key16, void *context, bool (*cancelled)(void *));
// Local route selection sends no payload. Never archive interface identifiers.
typedef struct {
    uint32_t index;
    bool tunnel, direct;
    uintptr_t away;
} LDRoute;
LDRoute ld_route(const char *host);
// The physical interface whose subnet holds the host, when the system would
// route it elsewhere, such as into a VPN. Zero when the system route is direct.
LDRoute ld_route_link(const char *host);
int ld_away_validate(const uint8_t *file, size_t size, const char *host);
LDRoute ld_away_open(const uint8_t *file, size_t size, const char *host);
// No registration or inner route. Never pass a check handle to a session.
int ld_router_validate(const uint8_t *file, size_t size);
LDRoute ld_router_open(const uint8_t *file, size_t size);
// Serial setup only. No console traffic. 0 pending, 4/6 authenticated, -1 failed.
int ld_away_step(LDRoute route);
void ld_away_close(LDRoute route); // once, after session stop and join
// Probe the configured address before each attempt. Call wake only on 2, start only on 1.
// Responses must match both source address and registered host ID. Wait up to 650 ms.
int ld_probe(const char *host, const uint8_t *mac6, LDRoute route); // 0 unavailable, 1 awake, 2 standby, -1 mismatch
bool ld_wake(const char *host, const uint8_t *reg16, LDRoute route);
LDSession *ld_start(const char *host, const uint8_t *reg16, const uint8_t *key16, LDRoute route, uint32_t kbps, LDCallbacks callbacks);

// PSN entry points accept only LumaDeck's own authorized grant. Fixed sizes
// must be checked by the caller before passing pointers. Never log these fields.
bool ld_psn_device_id(char *buffer, size_t capacity);
// Synchronous, no console request. Copy the 32-byte UID and bounded name
// inside the callback. An empty result succeeds without invoking it.
typedef void (*LDPSNDevice)(void *context, const uint8_t *uid32, const char *name);
// Borrowed for the synchronous device query only. Its lifetime ends before
// the setup handle exists. The callback may run during a transfer.
typedef struct {
    void *context;
    bool (*cancelled)(void *context);
} LDPSNLookup;
bool ld_psn_devices(const char *grant, void *context, LDPSNDevice device, LDPSNLookup lookup);
// Rechecks the bound PS5 against the current device list on the setup queue.
// Every non-null result requires exactly one ld_stop, even if never started.
LDSession *ld_psn_prepare(const char *grant, const uint8_t *currentMAC6, const uint8_t *boundMAC6,
                          const uint8_t *account8, const uint8_t *boundAccount8, const uint8_t *boundUID32,
                          uint32_t kbps, LDCallbacks callbacks, LDPSNLookup lookup);
// Single-use. Ask Swift at entry and immediately before the wake-capable
// request. A true consoleRequested bars all further wake attempts, even on error.
typedef bool (*LDPSNGate)(void *context, bool finalCheck);
bool ld_psn_start(LDSession *s, void *context, LDPSNGate mayRequest, bool *consoleRequested);
// Only off-queue exception. Hold the publication lock while calling cancel,
// then unpublish under that lock before ld_stop on the serial setup queue.
void ld_psn_cancel(LDSession *s);
// Console-free. Opens PlayStation's notification channel and an empty PSN
// session for this grant, prepares the local offer a connection would post,
// then removes everything. It names no console and sends no console request.
// Blocks for up to a minute. Returns the library's code for the session, 0
// on success, or -1 before any request. `network` receives the offer's code,
// or -1 when that step did not run.
int ld_psn_check(const char *grant, int *network);
// Error, warning and progress lines from the latest PSN setup, for a private
// local file. They can hold network addresses.
size_t ld_psn_report(char *buffer, size_t capacity);

void ld_input(LDSession *, const LDInput *);
void ld_login(LDSession *, const char *pin);
// Synchronously stop, join, fini and destroy. True only on a confirmed
// PSN registration mismatch, including one that raced cancellation.
bool ld_stop(LDSession *, bool requestRest);

// Pure checks shared by discovery and offline tests. Host IDs come from libchiaki.
bool ld_valid_host(const char *host);
int ld_host_state(const char *hostID, const uint8_t *mac6, bool standby);
