// Exercise the actual PS5 list parser and stop progress hook. No curl transfer
// occurs. Only the response body and HTTP status come from test doubles.
#include <assert.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <curl/curl.h>

static curl_xferinfo_callback progress;
static void *progress_data, *write_data;
typedef size_t (*FixtureWrite)(void *, size_t, size_t, void *);
static FixtureWrite write_body;
static const char *reply;
static bool cancelled, cancel_in_transfer;
static long timeout, enable_progress;
static curl_off_t maximum;
static unsigned transfers;

static CURLcode fixture_option(CURL *curl, CURLoption option, ...);

static CURLcode fixture_perform(CURL *curl) {
    assert(curl && progress && progress_data && write_body && write_data);
    assert(timeout == 5000 && maximum == 262144 && enable_progress == 0);
    ++transfers;
    assert(!progress(progress_data, 0, 0, 0, 0));
    if (cancel_in_transfer) {
        cancelled = true;
        assert(progress(progress_data, 0, 0, 0, 0));
        return CURLE_ABORTED_BY_CALLBACK;
    }
    size_t bytes = strlen(reply);
    assert(write_body((char *)reply, 1, bytes, write_data) == bytes);
    return CURLE_OK;
}

static CURLcode fixture_info(CURL *curl, CURLINFO option, ...) {
    assert(curl && option == CURLINFO_RESPONSE_CODE);
    va_list args;
    va_start(args, option);
    *va_arg(args, long *) = 200;
    va_end(args);
    return CURLE_OK;
}

#undef curl_easy_perform
#undef curl_easy_getinfo
#undef curl_easy_setopt
#define curl_easy_perform fixture_perform
#define curl_easy_getinfo fixture_info
#define curl_easy_setopt fixture_option
#include "remote/holepunch.c"

static CURLcode fixture_option(CURL *curl, CURLoption option, ...) {
    assert(curl);
    va_list args;
    va_start(args, option);
    switch (option) {
        case CURLOPT_XFERINFOFUNCTION: progress = va_arg(args, curl_xferinfo_callback); break;
        case CURLOPT_XFERINFODATA: progress_data = va_arg(args, LDDeviceLookup *); break;
        case CURLOPT_WRITEFUNCTION: write_body = va_arg(args, FixtureWrite); break;
        case CURLOPT_WRITEDATA: write_data = va_arg(args, void *); break;
        case CURLOPT_NOPROGRESS: enable_progress = va_arg(args, long); break;
        case CURLOPT_TIMEOUT_MS: timeout = va_arg(args, long); break;
        case CURLOPT_MAXFILESIZE_LARGE: maximum = va_arg(args, curl_off_t); break;
        default: break;
    }
    va_end(args);
    return CURLE_OK;
}

static bool stopped(void *context) {
    assert(context == &cancelled);
    return cancelled;
}

static void lookup(ChiakiLog *log, const char *body, bool success, size_t expected) {
    reply = body;
    enable_progress = 1;
    progress = NULL; progress_data = NULL;
    write_body = NULL; write_data = NULL;
    timeout = 0; maximum = 0;
    ChiakiHolepunchDeviceInfo *devices = NULL;
    size_t count = 0;
    ChiakiErrorCode result = chiaki_ld_list_devices("offline", CHIAKI_HOLEPUNCH_CONSOLE_TYPE_PS5,
                                                   &devices, &count, log, &cancelled, stopped);
    assert((result == CHIAKI_ERR_SUCCESS) == success);
    if (cancelled) assert(result == CHIAKI_ERR_CANCELED);
    if (success && expected) {
        assert(devices && count == expected);
        assert(devices[0].device_uid[31] == 0xaa && devices[0].remoteplay_enabled);
        assert(devices[0].device_name[0] == 'A');
        chiaki_holepunch_free_device_list(&devices);
    } else {
        assert(!devices);
    }
}

#define ID "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
#define ONE(id, name) "{\"clients\":[{\"duid\":\"" id "\",\"device\":" \
    "{\"name\":\"" name "\",\"enabledFeatures\":[\"remotePlay\"]}}]}"
int main(void) {
    alarm(8);
    ChiakiLog log;
    chiaki_log_init(&log, 0, NULL, NULL);
    cancelled = true;
    lookup(&log, "", false, 0);
    assert(!transfers);
    cancelled = false;
    cancel_in_transfer = true;
    lookup(&log, "", false, 0);
    assert(transfers == 1);
    cancel_in_transfer = cancelled = false;
    lookup(&log, ONE(ID, "A"), true, 1);
    lookup(&log, ONE(ID, "A1234567890123456789012345678901"), true, 1);
    lookup(&log, "{\"clients\":[]}", true, 0);
    lookup(&log, ONE("01", "A"), false, 0);
    lookup(&log, ONE(ID "A", "A"), false, 0);
    lookup(&log, ONE("zaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "A"), false, 0);
    lookup(&log, ONE(ID, "A\\u0000B"), false, 0);
    lookup(&log, ONE(ID, "A12345678901234567890123456789012"), true, 1);
    lookup(&log, ONE(ID, "A東京大阪京都神戸横浜広島"), true, 1);
    #define FOUR_WORDS "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    lookup(&log, ONE(ID, FOUR_WORDS FOUR_WORDS FOUR_WORDS FOUR_WORDS), true, 1);
    lookup(&log, ONE(ID, FOUR_WORDS FOUR_WORDS FOUR_WORDS FOUR_WORDS "A"), false, 0);
    lookup(&log, "{\"clients\":[{}]}", false, 0);
    lookup(&log, "{\"clients\":false}", false, 0);
    lookup(&log, "not JSON", false, 0);
    char many[256] = "{\"clients\":[{}";
    for (int i = 0; i < 64; ++i) strcat(many, ",{}");
    strcat(many, "]}");
    lookup(&log, many, false, 0);
    alarm(0);
    puts("Offline PS5 list checks passed for cancellation, deadlines and synthetic responses.");
}
