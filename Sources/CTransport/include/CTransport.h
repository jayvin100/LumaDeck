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
    void (*event)(void *, int status); // 1 connected, 2 quit/retryable, 3 quit/fatal, 4 login PIN required, 5 restricted display, 6 display resumed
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
int ld_away_validate(const uint8_t *file, size_t size, const char *host);
LDRoute ld_away_open(const uint8_t *file, size_t size, const char *host);
void ld_away_close(LDRoute route); // once, after session stop and join
// Probe the configured address before each attempt. Call wake only on 2, start only on 1.
// Responses must match both source address and registered host ID. Wait up to 650 ms.
int ld_probe(const char *host, const uint8_t *mac6, LDRoute route); // 0 unavailable, 1 awake, 2 standby, -1 mismatch
bool ld_wake(const char *host, const uint8_t *reg16, LDRoute route);
LDSession *ld_start(const char *host, const uint8_t *reg16, const uint8_t *key16, LDRoute route, uint32_t kbps, LDCallbacks callbacks);
void ld_input(LDSession *, const LDInput *);
void ld_login(LDSession *, const char *pin);
void ld_stop(LDSession *, bool requestRest); // synchronously stop, join, fini, destroy

// Pure checks shared by discovery and offline tests. Host IDs come from libchiaki.
bool ld_valid_host(const char *host);
int ld_host_state(const char *hostID, const uint8_t *mac6, bool standby);
